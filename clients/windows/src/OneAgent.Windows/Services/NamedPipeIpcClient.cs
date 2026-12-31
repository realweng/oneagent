using System.Buffers.Binary;
using System.Collections.Concurrent;
using System.Diagnostics;
using System.IO.Pipes;
using System.Text;
using System.Text.Json.Nodes;

namespace OneAgent.Windows.Services;

public sealed record IpcError(int Code, string ErrorCode, string Message)
{
    public bool IsOk => Code == 0 && string.IsNullOrEmpty(ErrorCode);
}

public sealed class IpcCallException : Exception
{
    public IpcError Error { get; }

    public IpcCallException(IpcError error) : base(error.Message)
    {
        Error = error;
    }
}

/// <summary>
/// Direct Named Pipe client for the Go daemon. Wire format is identical across
/// desktop platforms: 4-byte big-endian length prefix + UTF-8 JSON-RPC 2.0 frame,
/// capped at 16 MiB, authenticated with auth.hello / ipc_boot_token and kept
/// full-duplex so events.push notifications arrive while calls are in flight.
/// </summary>
public sealed class NamedPipeIpcClient : IAsyncDisposable
{
    public const int MaxFrameBytes = 16 * 1024 * 1024;

    private readonly SemaphoreSlim _writeGate = new(1, 1);
    private readonly ConcurrentDictionary<long, TaskCompletionSource<RpcReply>> _pending = new();
    private readonly object _stateGate = new();
    private NamedPipeClientStream? _pipe;
    private CancellationTokenSource? _cts;
    private Task? _readTask;
    private bool _connected;
    private bool _authenticated;
    private long _nextId;

    public bool IsConnected
    {
        get
        {
            lock (_stateGate)
            {
                return _connected;
            }
        }
    }

    public bool IsAuthenticated
    {
        get
        {
            lock (_stateGate)
            {
                return _authenticated;
            }
        }
    }

    public event Action<bool>? ConnectionChanged;
    public event Action<string, string>? ProtocolError;
    public event Action<JsonObject>? EventReceived;

    public static string ToPipeName(string endpoint)
    {
        var trimmed = (endpoint ?? "").Trim();
        const string prefix = @"\\.\pipe\";
        if (trimmed.StartsWith(prefix, StringComparison.OrdinalIgnoreCase))
        {
            return trimmed[prefix.Length..];
        }
        if (trimmed.Contains('\\') || trimmed.Contains('/'))
        {
            return "oneagentd-test-" + Fnv1a32(trimmed).ToString("x8");
        }
        return trimmed;
    }

    public async Task ConnectAsync(string endpoint, string bootToken, CancellationToken ct = default)
    {
        await DisconnectAsync().ConfigureAwait(false);
        if (string.IsNullOrEmpty(bootToken))
        {
            throw new IpcCallException(new IpcError(0, "ERR_IPC_AUTH", "missing boot token"));
        }
        var pipeName = ToPipeName(endpoint);
        var pipe = new NamedPipeClientStream(".", pipeName, PipeDirection.InOut, PipeOptions.Asynchronous);
        var diag = Diagnostics.Instance;
        var diagnosticsOn = diag.Enabled;
        var traceId = diagnosticsOn ? diag.NewTraceId() : "";
        var sw = diagnosticsOn ? Stopwatch.StartNew() : null;
        try
        {
            var connectTask = pipe.ConnectAsync(3000);
            if (ct.CanBeCanceled)
            {
                await connectTask.WaitAsync(ct).ConfigureAwait(false);
            }
            else
            {
                await connectTask.ConfigureAwait(false);
            }
        }
        catch (Exception ex)
        {
            pipe.Dispose();
            if (diagnosticsOn)
            {
                diag.RecordEvent("windows.pipe", "connect", traceId, sw!.Elapsed.TotalMilliseconds, 0, 0, "ERR_IPC_CONNECT");
            }
            throw new IpcCallException(new IpcError(0, "ERR_IPC_CONNECT", ex.Message));
        }
        lock (_stateGate)
        {
            _pipe = pipe;
            _cts = new CancellationTokenSource();
            var token = _cts.Token;
            _readTask = Task.Run(() => ReadLoopAsync(pipe, token));
        }
        try
        {
            var hello = new JsonObject { ["ipc_boot_token"] = bootToken };
            var result = await SendRequestAsync("auth.hello", hello, traceId, ct, internalRequest: true).ConfigureAwait(false);
            var authenticated = false;
            if (result?["authenticated"] is JsonValue authValue && authValue.TryGetValue<bool>(out var ok))
            {
                authenticated = ok;
            }
            if (!authenticated)
            {
                throw new IpcCallException(new IpcError(0, "ERR_IPC_AUTH", "daemon rejected auth.hello"));
            }
            lock (_stateGate)
            {
                _authenticated = true;
                _connected = true;
            }
            if (diagnosticsOn)
            {
                diag.RecordEvent("windows.pipe", "connect", traceId, sw!.Elapsed.TotalMilliseconds, 0, 0, "");
            }
            try
            {
                ConnectionChanged?.Invoke(true);
            }
            catch
            {
                // Listener errors must not break the auth sequence.
            }
        }
        catch (Exception ex)
        {
            await DisconnectAsync().ConfigureAwait(false);
            var errorCode = ex is IpcCallException callError ? callError.Error.ErrorCode : "ERR_IPC_AUTH";
            if (diagnosticsOn)
            {
                diag.RecordEvent("windows.pipe", "connect", traceId, sw!.Elapsed.TotalMilliseconds, 0, 0, errorCode);
            }
            if (ex is IpcCallException)
            {
                throw;
            }
            throw new IpcCallException(new IpcError(0, "ERR_IPC_AUTH", ex.Message));
        }
    }

    public async Task<JsonNode?> CallAsync(string method, JsonObject? parameters = null, CancellationToken ct = default)
    {
        lock (_stateGate)
        {
            if (!_authenticated || _pipe == null)
            {
                throw new IpcCallException(new IpcError(0, "ERR_IPC_DISCONNECTED", "not connected to OneAgent daemon"));
            }
        }
        return await SendRequestAsync(method, parameters, null, ct, internalRequest: false).ConfigureAwait(false);
    }

    public async Task DisconnectAsync()
    {
        NamedPipeClientStream? pipe;
        CancellationTokenSource? cts;
        Task? readTask;
        bool wasConnected;
        lock (_stateGate)
        {
            pipe = _pipe;
            _pipe = null;
            cts = _cts;
            _cts = null;
            readTask = _readTask;
            _readTask = null;
            wasConnected = _connected;
            _connected = false;
            _authenticated = false;
        }
        try
        {
            cts?.Cancel();
        }
        catch
        {
            // Ignore cancellation races.
        }
        if (pipe != null)
        {
            try
            {
                pipe.Dispose();
            }
            catch
            {
                // Ignore disposal races.
            }
        }
        if (readTask != null)
        {
            try
            {
                await readTask.ConfigureAwait(false);
            }
            catch
            {
                // Read loop errors are already surfaced through pending calls.
            }
        }
        cts?.Dispose();
        FailPending("ERR_CONNECTION_CLOSED", "pipe connection closed");
        if (wasConnected)
        {
            try
            {
                ConnectionChanged?.Invoke(false);
            }
            catch
            {
                // Listener errors are ignored.
            }
        }
    }

    public async ValueTask DisposeAsync()
    {
        await DisconnectAsync().ConfigureAwait(false);
        GC.SuppressFinalize(this);
    }

    private async Task<JsonNode?> SendRequestAsync(
        string method,
        JsonObject? parameters,
        string? traceId,
        CancellationToken ct,
        bool internalRequest)
    {
        var diag = Diagnostics.Instance;
        var diagnosticsOn = diag.Enabled;
        var effectiveTrace = "";
        if (diagnosticsOn)
        {
            effectiveTrace = string.IsNullOrEmpty(traceId) ? diag.NewTraceId() : traceId!;
        }
        NamedPipeClientStream? pipe;
        lock (_stateGate)
        {
            if (!internalRequest && (!_authenticated || _pipe == null))
            {
                throw new IpcCallException(new IpcError(0, "ERR_IPC_DISCONNECTED", "not connected to OneAgent daemon"));
            }
            pipe = _pipe;
        }
        if (pipe == null)
        {
            throw new IpcCallException(new IpcError(0, "ERR_IPC_DISCONNECTED", "not connected to OneAgent daemon"));
        }
        var id = Interlocked.Increment(ref _nextId);
        var request = new JsonObject
        {
            ["jsonrpc"] = "2.0",
            ["id"] = id,
            ["method"] = method,
        };
        if (parameters != null)
        {
            request["params"] = parameters.DeepClone();
        }
        if (diagnosticsOn)
        {
            request["trace_id"] = effectiveTrace;
        }
        var payload = Encoding.UTF8.GetBytes(request.ToJsonString());
        if (payload.Length > MaxFrameBytes)
        {
            throw new IpcCallException(new IpcError(0, "ERR_FRAME_TOO_LARGE", "request exceeds 16 MiB frame limit"));
        }
        var frame = new byte[4 + payload.Length];
        BinaryPrimitives.WriteUInt32BigEndian(frame.AsSpan(0, 4), (uint)payload.Length);
        payload.CopyTo(frame.AsSpan(4));

        var tcs = new TaskCompletionSource<RpcReply>(TaskCreationOptions.RunContinuationsAsynchronously);
        _pending[id] = tcs;
        var sw = diagnosticsOn ? Stopwatch.StartNew() : null;
        try
        {
            await _writeGate.WaitAsync(ct).ConfigureAwait(false);
            try
            {
                await pipe.WriteAsync(frame.AsMemory(0, frame.Length), ct).ConfigureAwait(false);
                await pipe.FlushAsync(ct).ConfigureAwait(false);
            }
            finally
            {
                _writeGate.Release();
            }
            var reply = await tcs.Task.WaitAsync(ct).ConfigureAwait(false);
            if (diagnosticsOn)
            {
                diag.RecordEvent(
                    "windows.pipe",
                    method,
                    effectiveTrace,
                    sw!.Elapsed.TotalMilliseconds,
                    reply.Bytes,
                    frame.Length,
                    reply.Error?.ErrorCode ?? "");
            }
            if (reply.Error != null)
            {
                throw new IpcCallException(reply.Error);
            }
            return reply.Result;
        }
        catch (IpcCallException)
        {
            throw;
        }
        catch (OperationCanceledException)
        {
            _pending.TryRemove(id, out _);
            if (diagnosticsOn)
            {
                diag.RecordEvent("windows.pipe", method, effectiveTrace, sw!.Elapsed.TotalMilliseconds, 0, frame.Length, "ERR_CANCELLED");
            }
            throw;
        }
        catch (Exception ex)
        {
            _pending.TryRemove(id, out _);
            if (diagnosticsOn)
            {
                diag.RecordEvent("windows.pipe", method, effectiveTrace, sw!.Elapsed.TotalMilliseconds, 0, frame.Length, "ERR_IPC_WRITE");
            }
            throw new IpcCallException(new IpcError(0, "ERR_IPC_WRITE", ex.Message));
        }
    }

    private async Task ReadLoopAsync(NamedPipeClientStream pipe, CancellationToken ct)
    {
        var header = new byte[4];
        try
        {
            while (!ct.IsCancellationRequested)
            {
                await pipe.ReadExactlyAsync(header.AsMemory(0, 4), ct).ConfigureAwait(false);
                var length = BinaryPrimitives.ReadUInt32BigEndian(header);
                if (length == 0 || length > MaxFrameBytes)
                {
                    ProtocolError?.Invoke("ERR_INVALID_FRAME", "invalid Named Pipe frame length");
                    break;
                }
                var payload = new byte[length];
                await pipe.ReadExactlyAsync(payload.AsMemory(0, (int)length), ct).ConfigureAwait(false);
                HandlePayload(payload);
            }
        }
        catch (OperationCanceledException)
        {
            // Expected shutdown path.
        }
        catch (EndOfStreamException)
        {
            if (!ct.IsCancellationRequested)
            {
                ProtocolError?.Invoke("ERR_IPC_EOF", "daemon closed the Named Pipe");
            }
        }
        catch (IOException ex)
        {
            if (!ct.IsCancellationRequested)
            {
                ProtocolError?.Invoke("ERR_IPC_READ", ex.Message);
            }
        }
        catch (ObjectDisposedException)
        {
            // Pipe was disposed during disconnect.
        }
        finally
        {
            FailPending("ERR_CONNECTION_CLOSED", "Named Pipe read loop stopped");
            bool notify;
            lock (_stateGate)
            {
                notify = _connected;
                _connected = false;
                _authenticated = false;
            }
            if (notify)
            {
                try
                {
                    ConnectionChanged?.Invoke(false);
                }
                catch
                {
                    // Listener errors are ignored.
                }
            }
        }
    }

    private void HandlePayload(byte[] payload)
    {
        JsonObject? root;
        try
        {
            root = JsonNode.Parse(payload) as JsonObject;
        }
        catch
        {
            ProtocolError?.Invoke("ERR_INVALID_JSON", "invalid JSON payload from daemon");
            return;
        }
        if (root == null)
        {
            ProtocolError?.Invoke("ERR_INVALID_JSON", "expected JSON object");
            return;
        }
        var method = JsonString(root["method"]);
        var id = JsonLong(root["id"]);
        if (id == null && method.Length > 0)
        {
            if (method == "events.push")
            {
                HandleEvent(root["params"], payload.Length);
            }
            return;
        }
        if (id == null || !_pending.TryRemove(id.Value, out var tcs))
        {
            return;
        }
        var errorNode = root["error"] as JsonObject;
        if (errorNode != null)
        {
            var code = (int?)JsonLong(errorNode["code"]) ?? -32000;
            var errorCode = JsonString(errorNode["error_code"]);
            if (string.IsNullOrEmpty(errorCode))
            {
                errorCode = "ERR_RPC_" + code;
            }
            var message = JsonString(errorNode["message"], "RPC error");
            tcs.TrySetResult(new RpcReply
            {
                Error = new IpcError(code, errorCode, message),
                Bytes = payload.Length,
            });
            return;
        }
        tcs.TrySetResult(new RpcReply
        {
            Result = root["result"]?.DeepClone(),
            Bytes = payload.Length,
        });
    }

    private void HandleEvent(JsonNode? paramsNode, int payloadBytes)
    {
        var ev = (paramsNode as JsonObject)?.DeepClone() as JsonObject;
        if (ev == null)
        {
            return;
        }
        var diag = Diagnostics.Instance;
        if (diag.Enabled)
        {
            var eventName = JsonString(ev["event"]);
            var traceId = JsonString(ev["trace_id"]);
            var threadId = JsonString(ev["thread_id"]);
            var extra = new JsonObject
            {
                ["event"] = eventName,
                ["thread_id"] = threadId,
            };
            diag.RecordEvent("windows.pipe.event", eventName, traceId, 0, payloadBytes, 0, "", extra);
        }
        try
        {
            EventReceived?.Invoke(ev);
        }
        catch
        {
            // Event listeners are isolated from the pipe read loop.
        }
    }

    private void FailPending(string errorCode, string message)
    {
        foreach (var key in _pending.Keys)
        {
            if (_pending.TryRemove(key, out var tcs))
            {
                tcs.TrySetException(new IpcCallException(new IpcError(0, errorCode, message)));
            }
        }
    }

    private static string JsonString(JsonNode? node, string fallback = "")
    {
        if (node is JsonValue value && value.TryGetValue<string>(out var text))
        {
            return text;
        }
        return fallback;
    }

    private static long? JsonLong(JsonNode? node)
    {
        if (node is JsonValue value)
        {
            if (value.TryGetValue<long>(out var asLong))
            {
                return asLong;
            }
            if (value.TryGetValue<int>(out var asInt))
            {
                return asInt;
            }
        }
        return null;
    }

    private static uint Fnv1a32(string value)
    {
        var hash = 2166136261u;
        foreach (var b in Encoding.UTF8.GetBytes(value))
        {
            hash ^= b;
            hash *= 16777619u;
        }
        return hash;
    }

    private sealed class RpcReply
    {
        public JsonNode? Result { get; init; }
        public IpcError? Error { get; init; }
        public int Bytes { get; init; }
    }
}
