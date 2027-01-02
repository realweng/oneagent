using System.Threading;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Xaml;
using Microsoft.Windows.AppLifecycle;
using OneAgent.Windows.Services;

namespace OneAgent.Windows;

public partial class App : Application
{
    private const string InstanceMutexName = @"Local\OneAgent.Windows.Gui.SingleInstance";
    private const string ActivationEventName = @"Local\OneAgent.Windows.Gui.Activate";
    private const string AppInstanceKey = "oneagent-main-window";

    private static Mutex? _instanceMutex;
    private static EventWaitHandle? _activationEvent;
    private Window? _mainWindow;
    private DispatcherQueue? _dispatcherQueue;

    public App()
    {
        InitializeComponent();
        _dispatcherQueue = DispatcherQueue.GetForCurrentThread();
        var paths = DaemonPaths.Resolve();
        var settings = SettingsStore.Load(paths.DataDir);
        Localization.SetLanguage(settings.Language);
        Diagnostics.Instance.Configure(settings.EffectiveDebugEnabled, paths.DataDir);
    }

    protected override void OnLaunched(LaunchActivatedEventArgs args)
    {
        if (!AcquireSingleInstance())
        {
            SignalExistingInstance();
            Exit();
            return;
        }

        try
        {
            AppInstance.GetCurrent().Activated += OnAppInstanceActivated;
        }
        catch
        {
            // AppInstance activation callbacks are unavailable for some unpackaged launches;
            // the named activation event still redirects focus to the primary window.
        }

        _mainWindow = new MainWindow();
        _mainWindow.Activate();
        StartActivationListener();
    }

    private static string InstanceScopeSuffix()
    {
        var scope = DaemonPaths.Resolve().SessionScope;
        return string.IsNullOrEmpty(scope) ? "" : "." + scope;
    }

    private static bool AcquireSingleInstance()
    {
        var suffix = InstanceScopeSuffix();
        try
        {
            _instanceMutex = new Mutex(initiallyOwned: true, InstanceMutexName + suffix, out var createdNew);
            if (!createdNew)
            {
                return false;
            }
        }
        catch (AbandonedMutexException)
        {
            // Previous owner crashed; the mutex is now owned by this process.
        }
        catch
        {
            // Fall through to AppInstance registration below.
        }

        try
        {
            var mainInstance = AppInstance.FindOrRegisterForKey(AppInstanceKey + suffix);
            if (!mainInstance.IsCurrent)
            {
                _ = mainInstance.RedirectActivationToAsync(AppInstance.GetCurrent().GetActivatedEventArgs());
                return false;
            }
        }
        catch
        {
            // Unpackaged WinUI apps may not support AppInstance key registration; the
            // named mutex above remains the authoritative single-instance guard.
        }
        return true;
    }

    private static void SignalExistingInstance()
    {
        var suffix = InstanceScopeSuffix();
        try
        {
            var mainInstance = AppInstance.FindOrRegisterForKey(AppInstanceKey + suffix);
            if (!mainInstance.IsCurrent)
            {
                mainInstance.RedirectActivationToAsync(AppInstance.GetCurrent().GetActivatedEventArgs()).AsTask().Wait(1500);
            }
        }
        catch
        {
            // Best-effort activation redirect.
        }
        try
        {
            using var handle = EventWaitHandle.OpenExisting(ActivationEventName + suffix);
            handle.Set();
        }
        catch
        {
            // No primary activation event exists (e.g. older build); nothing more to do.
        }
    }

    private void StartActivationListener()
    {
        try
        {
            _activationEvent = new EventWaitHandle(false, EventResetMode.AutoReset, ActivationEventName + InstanceScopeSuffix(), out _);
        }
        catch
        {
            return;
        }
        var listener = new Thread(() =>
        {
            while (true)
            {
                try
                {
                    if (!_activationEvent.WaitOne())
                    {
                        continue;
                    }
                    _dispatcherQueue?.TryEnqueue(ActivateMainWindow);
                }
                catch
                {
                    break;
                }
            }
        })
        {
            IsBackground = true,
            Name = "OneAgentSingleInstanceActivation",
        };
        listener.Start();
    }

    private void OnAppInstanceActivated(object? sender, AppActivationArguments args)
    {
        _dispatcherQueue?.TryEnqueue(ActivateMainWindow);
    }

    private void ActivateMainWindow()
    {
        if (_mainWindow is MainWindow main)
        {
            main.Activate();
            main.BringToForeground();
        }
    }
}
