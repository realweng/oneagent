package update

import (
	"context"
	"crypto/sha256"
	"errors"
	"io"
	"log/slog"
	"net/http"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"time"

	"oneagent/internal/diag"
)

type downloadJob struct {
	gen            uint64
	ctx            context.Context
	cancelCause    context.CancelCauseFunc
	cancelTimeout  context.CancelFunc
	version        string
	tag            string
	asset          AssetInfo
	assetURL       string
	expectedDigest []byte
	tagDir         string
	finalPath      string
	done           chan struct{}
}

type progressWriter struct {
	s        *Service
	gen      uint64
	w        io.Writer
	written  int64
	lastEmit time.Time
}

func (p *progressWriter) Write(b []byte) (int, error) {
	n, err := p.w.Write(b)
	if n > 0 {
		p.written += int64(n)
		var emit *Status
		p.s.mu.Lock()
		if !p.s.closed && p.s.downloadGen == p.gen && p.s.status.Download != nil {
			p.s.status.Download.BytesDownloaded = p.written
			total := p.s.status.Download.TotalBytes
			if total > 0 {
				pct := int((p.written * 100) / total)
				if pct > 99 {
					pct = 99
				}
				if pct < 0 {
					pct = 0
				}
				p.s.status.Download.Percent = pct
			}
			nowFn := p.s.opts.Now
			if nowFn == nil {
				nowFn = time.Now
			}
			now := nowFn()
			if p.lastEmit.IsZero() || now.Sub(p.lastEmit) >= DefaultProgressEvery {
				p.lastEmit = now
				snap := cloneStatus(p.s.status)
				emit = &snap
			}
		}
		p.s.mu.Unlock()
		if emit != nil {
			p.s.notify(*emit)
		}
	}
	return n, err
}

type stallCancelReader struct {
	r       io.Reader
	timeout time.Duration
	cancel  context.CancelCauseFunc
}

func (r *stallCancelReader) Read(p []byte) (int, error) {
	timer := time.AfterFunc(r.timeout, func() {
		if r.cancel != nil {
			r.cancel(errStalled)
		}
	})
	n, err := r.r.Read(p)
	timer.Stop()
	return n, err
}

func (s *Service) runDownload(job downloadJob) {
	defer s.wg.Done()
	defer job.cancelTimeout()
	defer close(job.done)
	end := diag.StartSpan(job.ctx, "update", "download")

	var opErr *Error
	downloaded := int64(0)
	tempPath := filepath.Join(job.tagDir, job.asset.Name+"."+strconv.FormatUint(job.gen, 10)+".part")
	renamed := false
	defer func() {
		if !renamed {
			_ = os.Remove(tempPath)
		}
	}()

	fail := func(err error) {
		if err == nil {
			err = newError(ErrCodeDownloadFailed, "download failed")
		}
		if ue := asUpdateError(err); ue != nil {
			opErr = ue
		} else if cause := context.Cause(job.ctx); cause != nil && errors.Is(cause, errUserCanceled) {
			opErr = newError(ErrCodeCancelledExternal, "download canceled")
		} else if cause != nil && errors.Is(cause, errStalled) {
			opErr = newError(ErrCodeDownloadFailed, "download stalled")
		} else if cause != nil && errors.Is(cause, errDownloadTimeout) {
			opErr = newError(ErrCodeDownloadFailed, "download timed out")
		} else if errors.Is(job.ctx.Err(), context.Canceled) {
			opErr = newError(ErrCodeCancelledExternal, "download canceled")
		} else if errors.Is(job.ctx.Err(), context.DeadlineExceeded) {
			opErr = newError(ErrCodeDownloadFailed, "download timed out")
		} else {
			opErr = newError(ErrCodeDownloadFailed, "download failed")
		}
	}

	req, err := http.NewRequestWithContext(job.ctx, http.MethodGet, job.assetURL, nil)
	if err != nil {
		fail(newError(ErrCodeDownloadFailed, "failed to build download request"))
		s.finishDownload(job, opErr, false, downloaded)
		end(slog.String("err_code", opErr.Code))
		return
	}
	req.Header.Set("User-Agent", productName+"/"+s.opts.CurrentVersion)
	req.Header.Set("Accept-Encoding", "identity")
	resp, err := s.clients.download.Do(req)
	if err != nil {
		fail(err)
		opErr = classifyDownloadCause(job.ctx, opErr)
		s.finishDownload(job, opErr, false, downloaded)
		end(slog.String("err_code", opErr.Code))
		return
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		fail(newError(ErrCodeDownloadFailed, "download server returned an unexpected status"))
		s.finishDownload(job, opErr, false, downloaded)
		end(slog.String("err_code", opErr.Code))
		return
	}
	if enc := strings.TrimSpace(strings.ToLower(resp.Header.Get("Content-Encoding"))); enc != "" && enc != "identity" {
		fail(newError(ErrCodeDownloadFailed, "unexpected download content encoding"))
		s.finishDownload(job, opErr, false, downloaded)
		end(slog.String("err_code", opErr.Code))
		return
	}
	if resp.ContentLength > MaxAssetBytes {
		fail(newError(ErrCodeDownloadFailed, "download exceeds size limit"))
		s.finishDownload(job, opErr, false, downloaded)
		end(slog.String("err_code", opErr.Code))
		return
	}
	if resp.ContentLength >= 0 && job.asset.Size > 0 && resp.ContentLength != job.asset.Size {
		fail(newError(ErrCodeDownloadFailed, "download size does not match release metadata"))
		s.finishDownload(job, opErr, false, downloaded)
		end(slog.String("err_code", opErr.Code))
		return
	}
	f, err := os.OpenFile(tempPath, os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0o600)
	if err != nil {
		fail(newError(ErrCodeDownloadFailed, "unable to create staging file"))
		s.finishDownload(job, opErr, false, downloaded)
		end(slog.String("err_code", opErr.Code))
		return
	}
	hasher := sha256.New()
	progress := &progressWriter{s: s, gen: job.gen, w: f}
	bodyReader := &stallCancelReader{r: resp.Body, timeout: s.opts.StallTimeout, cancel: job.cancelCause}
	limited := io.LimitReader(bodyReader, MaxAssetBytes+1)
	buf := make([]byte, 64*1024)
	n, copyErr := io.CopyBuffer(io.MultiWriter(progress, hasher), limited, buf)
	downloaded = n
	var syncErr error
	if copyErr == nil {
		syncErr = f.Sync()
	}
	closeErr := f.Close()
	if copyErr != nil {
		fail(copyErr)
		opErr = classifyDownloadCause(job.ctx, opErr)
		s.finishDownload(job, opErr, false, downloaded)
		end(slog.String("err_code", opErr.Code))
		return
	}
	if syncErr != nil || closeErr != nil {
		fail(newError(ErrCodeDownloadFailed, "failed to finalize download"))
		s.finishDownload(job, opErr, false, downloaded)
		end(slog.String("err_code", opErr.Code))
		return
	}
	if cause := context.Cause(job.ctx); cause != nil {
		fail(cause)
		opErr = classifyDownloadCause(job.ctx, opErr)
		s.finishDownload(job, opErr, false, downloaded)
		end(slog.String("err_code", opErr.Code))
		return
	}
	if n > MaxAssetBytes {
		fail(newError(ErrCodeDownloadFailed, "download exceeds size limit"))
		s.finishDownload(job, opErr, false, downloaded)
		end(slog.String("err_code", opErr.Code))
		return
	}
	if job.asset.Size > 0 && n != job.asset.Size {
		fail(newError(ErrCodeDownloadFailed, "download size does not match release metadata"))
		s.finishDownload(job, opErr, false, downloaded)
		end(slog.String("err_code", opErr.Code))
		return
	}
	if resp.ContentLength >= 0 && n != resp.ContentLength {
		fail(newError(ErrCodeDownloadFailed, "download length does not match response metadata"))
		s.finishDownload(job, opErr, false, downloaded)
		end(slog.String("err_code", opErr.Code))
		return
	}
	if !digestsEqual(hasher.Sum(nil), job.expectedDigest) {
		fail(newError(ErrCodeChecksumMismatch, "download checksum mismatch"))
		s.finishDownload(job, opErr, false, downloaded)
		end(slog.String("err_code", opErr.Code))
		return
	}
	if verr := s.verifyDownloadHash(job.ctx, tempPath, job.asset.Size, job.asset.SHA256); verr != nil {
		if cause := context.Cause(job.ctx); cause != nil {
			fail(cause)
			opErr = classifyDownloadCause(job.ctx, opErr)
		} else if CodeOf(verr) == ErrCodeChecksumMismatch {
			fail(newError(ErrCodeChecksumMismatch, "download checksum mismatch"))
		} else {
			fail(newError(ErrCodeDownloadFailed, "failed to verify staged artifact"))
		}
		s.finishDownload(job, opErr, false, downloaded)
		end(slog.String("err_code", opErr.Code))
		return
	}
	if cause := context.Cause(job.ctx); cause != nil {
		fail(cause)
		opErr = classifyDownloadCause(job.ctx, opErr)
		s.finishDownload(job, opErr, false, downloaded)
		end(slog.String("err_code", opErr.Code))
		return
	}
	if err := os.Chmod(tempPath, 0o644); err != nil {
		fail(newError(ErrCodeDownloadFailed, "failed to set artifact permissions"))
		s.finishDownload(job, opErr, false, downloaded)
		end(slog.String("err_code", opErr.Code))
		return
	}
	if cause := context.Cause(job.ctx); cause != nil {
		fail(cause)
		opErr = classifyDownloadCause(job.ctx, opErr)
		s.finishDownload(job, opErr, false, downloaded)
		end(slog.String("err_code", opErr.Code))
		return
	}
	if fi, lerr := os.Lstat(job.finalPath); lerr == nil {
		if !fi.Mode().IsRegular() || fi.Mode()&os.ModeSymlink != 0 {
			fail(newError(ErrCodeDownloadFailed, "staging target is unsafe"))
			s.finishDownload(job, opErr, false, downloaded)
			end(slog.String("err_code", opErr.Code))
			return
		}
		if rerr := os.Remove(job.finalPath); rerr != nil {
			fail(newError(ErrCodeDownloadFailed, "failed to replace cached artifact"))
			s.finishDownload(job, opErr, false, downloaded)
			end(slog.String("err_code", opErr.Code))
			return
		}
	} else if !os.IsNotExist(lerr) {
		fail(newError(ErrCodeDownloadFailed, "unable to inspect staging target"))
		s.finishDownload(job, opErr, false, downloaded)
		end(slog.String("err_code", opErr.Code))
		return
	}
	if s.isClosed() {
		fail(newError(ErrCodeCancelledExternal, "download canceled"))
		s.finishDownload(job, opErr, false, downloaded)
		end(slog.String("err_code", opErr.Code))
		return
	}
	// Mark verifying state briefly in memory for pollers and push subscribers.
	var verifyingSnap *Status
	s.mu.Lock()
	if !s.closed && s.downloadGen == job.gen && s.status.Download != nil {
		s.status.Download.State = "verifying"
		s.status.Download.BytesDownloaded = n
		s.status.Download.Percent = 100
		snap := cloneStatus(s.status)
		verifyingSnap = &snap
	}
	s.mu.Unlock()
	if verifyingSnap != nil {
		s.notify(*verifyingSnap)
	}
	if err := os.Rename(tempPath, job.finalPath); err != nil {
		fail(newError(ErrCodeDownloadFailed, "failed to finalize staged artifact"))
		s.finishDownload(job, opErr, false, downloaded)
		end(slog.String("err_code", opErr.Code))
		return
	}
	renamed = true
	if err := s.syncDir(job.tagDir); err != nil {
		_ = os.Remove(job.finalPath)
		fail(newError(ErrCodeDownloadFailed, "failed to make staged artifact durable"))
		s.finishDownload(job, opErr, false, downloaded)
		end(slog.String("err_code", opErr.Code))
		return
	}
	// A cancel/Close that lands after rename must not leave a ready artifact
	// or report success.
	if cause := context.Cause(job.ctx); cause != nil || s.isClosed() {
		_ = os.Remove(job.finalPath)
		if cause != nil {
			fail(cause)
			opErr = classifyDownloadCause(job.ctx, opErr)
		} else {
			fail(newError(ErrCodeCancelledExternal, "download canceled"))
		}
		s.finishDownload(job, opErr, false, downloaded)
		end(slog.String("err_code", opErr.Code))
		return
	}
	s.finishDownload(job, nil, true, n)
	end()
}

func classifyDownloadCause(ctx context.Context, current *Error) *Error {
	cause := context.Cause(ctx)
	switch {
	case cause != nil && errors.Is(cause, errUserCanceled):
		return newError(ErrCodeCancelledExternal, "download canceled")
	case cause != nil && errors.Is(cause, errStalled):
		return newError(ErrCodeDownloadFailed, "download stalled")
	case cause != nil && errors.Is(cause, errDownloadTimeout):
		return newError(ErrCodeDownloadFailed, "download timed out")
	case errors.Is(ctx.Err(), context.DeadlineExceeded):
		return newError(ErrCodeDownloadFailed, "download timed out")
	case errors.Is(ctx.Err(), context.Canceled):
		return newError(ErrCodeCancelledExternal, "download canceled")
	default:
		if current != nil {
			return current
		}
		return newError(ErrCodeDownloadFailed, "download failed")
	}
}

func asUpdateError(err error) *Error {
	var ue *Error
	if errors.As(err, &ue) {
		return ue
	}
	return nil
}

func (s *Service) finishDownload(job downloadJob, opErr *Error, success bool, downloaded int64) {
	removeFinal := false
	s.mu.Lock()
	if s.closed {
		s.downloading = false
		s.mu.Unlock()
		if success {
			_ = os.Remove(job.finalPath)
		}
		return
	}
	if s.downloadGen != job.gen {
		s.mu.Unlock()
		return
	}
	if success && job.ctx.Err() != nil {
		success = false
		opErr = classifyDownloadCause(job.ctx, newError(ErrCodeCancelledExternal, "download canceled"))
		removeFinal = true
	}
	s.downloading = false
	s.cancelDown = nil
	s.downloadDone = nil
	if success {
		st := &StagedArtifact{
			Version:  job.version,
			Tag:      job.tag,
			Name:     job.asset.Name,
			Path:     job.finalPath,
			Size:     job.asset.Size,
			SHA256:   job.asset.SHA256,
			Kind:     job.asset.Kind,
			Verified: true,
		}
		s.status.Staged = st
		s.status.State = "ready"
		s.status.Error = nil
		s.status.Download = &DownloadStatus{
			Version:         job.version,
			AssetName:       job.asset.Name,
			BytesDownloaded: downloaded,
			TotalBytes:      job.asset.Size,
			Percent:         100,
			State:           "ready",
		}
		s.cleanupCacheLocked()
		_ = s.saveStateLocked()
	} else {
		if s.status.Download == nil {
			s.status.Download = &DownloadStatus{Version: job.version, AssetName: job.asset.Name, TotalBytes: job.asset.Size}
		}
		s.status.Download.BytesDownloaded = downloaded
		if opErr != nil && opErr.Code == ErrCodeCancelledExternal {
			s.status.Download.State = "canceled"
			s.status.Error = nil
			if s.status.Staged != nil {
				s.status.State = "ready"
			} else {
				s.status.State = "idle"
			}
		} else {
			if opErr == nil {
				opErr = newError(ErrCodeDownloadFailed, "download failed")
			}
			s.status.Download.State = "failed"
			s.status.Error = &ErrorInfo{Code: opErr.Code, Message: opErr.Message}
			s.status.State = "error"
			if opErr.Code == ErrCodeChecksumMismatch {
				s.etag = ""
				s.etagCheck = nil
				s.etagAssetURL = ""
				s.assetURL = ""
				s.status.Check = nil
				s.status.Staged = nil
			}
			s.cleanupCacheLocked()
			_ = s.saveStateLocked()
		}
	}
	snap := cloneStatus(s.status)
	s.mu.Unlock()
	if removeFinal {
		_ = os.Remove(job.finalPath)
	}
	s.notify(snap)
}
