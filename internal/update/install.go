package update

import (
	"path/filepath"
)

const (
	installMsgLinuxLaunched   = "Package installer launched. Complete the installation and restart OneAgent."
	installMsgLinuxStaged     = "No package opener is available. Run the command manually, then restart OneAgent."
	installMsgDarwinLaunched  = "Disk image opened. Drag " + productName + " to Applications, then restart."
	installMsgWindowsLaunched = "App Installer launched. Follow the prompts and restart " + productName + "; unsigned or untrusted MSIX packages may be rejected."
)

func linuxCommandHint(kind, absPath string) string {
	switch kind {
	case "deb":
		return "sudo apt install " + posixShellQuote(absPath)
	case "rpm":
		return "sudo dnf install " + posixShellQuote(absPath)
	default:
		return ""
	}
}

func (s *Service) handoffArtifact(staged StagedArtifact, asset AssetInfo) (InstallResult, error) {
	absPath, err := filepath.Abs(staged.Path)
	if err != nil {
		return InstallResult{}, newError(ErrCodeInstallFailed, "unable to resolve artifact path")
	}
	openFn := s.opts.OpenFunc
	if openFn == nil {
		openFn = defaultOpenArtifact
	}
	base := InstallResult{
		ManualInstallRequired: true,
		RestartRequired:       false,
		ArtifactPath:          absPath,
		Version:               staged.Version,
	}
	switch s.opts.Platform {
	case "linux":
		if staged.Kind != "deb" && staged.Kind != "rpm" {
			return InstallResult{}, newError(ErrCodeUnsupported, "unsupported Linux update artifact")
		}
		base.CommandHint = linuxCommandHint(staged.Kind, absPath)
		if err := openFn("/usr/bin/xdg-open", absPath); err == nil {
			base.Status = "installer_launched"
			base.Message = installMsgLinuxLaunched
			return base, nil
		}
		base.Status = "staged"
		base.Message = installMsgLinuxStaged
		return base, nil
	case "darwin":
		if staged.Kind != "dmg" {
			return InstallResult{}, newError(ErrCodeUnsupported, "unsupported macOS update artifact")
		}
		setQuarantine(absPath)
		if err := openFn("/usr/bin/open", absPath); err != nil {
			return InstallResult{}, newError(ErrCodeInstallFailed, "failed to open the DMG installer")
		}
		base.Status = "installer_launched"
		base.Message = installMsgDarwinLaunched
		return base, nil
	case "windows":
		if staged.Kind != "msix" {
			return InstallResult{}, newError(ErrCodeUnsupported, "unsupported Windows update artifact")
		}
		if err := openFn("", absPath); err != nil {
			return InstallResult{}, newError(ErrCodeInstallFailed, "failed to launch the MSIX installer")
		}
		base.Status = "installer_launched"
		base.Message = installMsgWindowsLaunched
		return base, nil
	default:
		return InstallResult{}, newError(ErrCodeUnsupported, "unsupported platform")
	}
}
