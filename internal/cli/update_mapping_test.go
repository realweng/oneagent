package cli

import (
	"errors"
	"testing"

	"oneagent/internal/transport"
	"oneagent/internal/update"
)

func TestMapUpdateErrorTable(t *testing.T) {
	cases := []struct {
		errCode       string
		wantCode      int
		wantErrorCode string
	}{
		{update.ErrCodeBusy, transport.CodeConflict, update.ErrCodeBusy},
		{update.ErrCodeCancelledExternal, transport.CodeInternalError, transport.ErrCodeCancelled},
		{update.ErrCodeNotChecked, transport.CodeInvalidRequest, update.ErrCodeNotChecked},
		{update.ErrCodeNoAsset, transport.CodeInvalidRequest, update.ErrCodeNoAsset},
		{update.ErrCodeNoChecksum, transport.CodeInvalidRequest, update.ErrCodeNoChecksum},
		{update.ErrCodeNotAvailable, transport.CodeInvalidRequest, update.ErrCodeNotAvailable},
		{update.ErrCodeNotStaged, transport.CodeInvalidRequest, update.ErrCodeNotStaged},
		{update.ErrCodeChecksumMismatch, transport.CodeInvalidRequest, update.ErrCodeChecksumMismatch},
		{update.ErrCodeUnsupported, transport.CodeInvalidRequest, update.ErrCodeUnsupported},
		{update.ErrCodeCheckFailed, transport.CodeInternalError, update.ErrCodeCheckFailed},
		{update.ErrCodeDownloadFailed, transport.CodeInternalError, update.ErrCodeDownloadFailed},
		{update.ErrCodeInstallFailed, transport.CodeInternalError, update.ErrCodeInstallFailed},
	}
	for _, tc := range cases {
		t.Run(tc.errCode, func(t *testing.T) {
			rpcErr := mapUpdateError(&update.Error{Code: tc.errCode, Message: "bounded message"})
			if rpcErr.Code != tc.wantCode || rpcErr.ErrorCode != tc.wantErrorCode {
				t.Fatalf("mapUpdateError(%s) = {%d %s}, want {%d %s}", tc.errCode, rpcErr.Code, rpcErr.ErrorCode, tc.wantCode, tc.wantErrorCode)
			}
			if rpcErr.Message != "bounded message" {
				t.Fatalf("message = %q", rpcErr.Message)
			}
		})
	}
	t.Run("unknown error maps to internal", func(t *testing.T) {
		rpcErr := mapUpdateError(errors.New("boom"))
		if rpcErr.Code != transport.CodeInternalError || rpcErr.ErrorCode != transport.ErrCodeInternal {
			t.Fatalf("unexpected mapping: %+v", rpcErr)
		}
	})
	t.Run("transport constants match update codes", func(t *testing.T) {
		pairs := [][2]string{
			{transport.ErrCodeUpdateCheckFailed, update.ErrCodeCheckFailed},
			{transport.ErrCodeUpdateNoAsset, update.ErrCodeNoAsset},
			{transport.ErrCodeUpdateNoChecksum, update.ErrCodeNoChecksum},
			{transport.ErrCodeUpdateNotChecked, update.ErrCodeNotChecked},
			{transport.ErrCodeUpdateNotAvailable, update.ErrCodeNotAvailable},
			{transport.ErrCodeUpdateDownloadFailed, update.ErrCodeDownloadFailed},
			{transport.ErrCodeUpdateChecksum, update.ErrCodeChecksumMismatch},
			{transport.ErrCodeUpdateBusy, update.ErrCodeBusy},
			{transport.ErrCodeUpdateNotStaged, update.ErrCodeNotStaged},
			{transport.ErrCodeUpdateUnsupported, update.ErrCodeUnsupported},
			{transport.ErrCodeUpdateInstallFailed, update.ErrCodeInstallFailed},
			{transport.ErrCodeCancelled, update.ErrCodeCancelledExternal},
		}
		for _, pair := range pairs {
			if pair[0] != pair[1] {
				t.Errorf("transport constant %q != update constant %q", pair[0], pair[1])
			}
		}
	})
	t.Run("numeric codes", func(t *testing.T) {
		if transport.CodeConflict != -32009 {
			t.Fatalf("CodeConflict = %d", transport.CodeConflict)
		}
		if transport.CodeInvalidRequest != -32600 {
			t.Fatalf("CodeInvalidRequest = %d", transport.CodeInvalidRequest)
		}
		if transport.CodeInternalError != -32603 {
			t.Fatalf("CodeInternalError = %d", transport.CodeInternalError)
		}
	})
}
