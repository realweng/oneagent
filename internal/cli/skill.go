package cli

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"strings"

	"oneagent/internal/orchestrator"
)

func printSkillUsage(w io.Writer) {
	fmt.Fprintln(w, "Usage: oneagent skill <lock|verify|status> [--workspace <path>] [--skills-dir <rel>] [--lock <path>]")
}

func runSkill(args []string, stdout, stderr io.Writer) int {
	if len(args) == 0 {
		printSkillUsage(stderr)
		return 2
	}
	sub := args[0]
	if sub == "-h" || sub == "--help" {
		printSkillUsage(stdout)
		return 0
	}
	workspace, skillsDir, lockPath := "", "", ""
	missingValue := func(flag string) int {
		fmt.Fprintf(stderr, "skill flag %s requires a value\n", flag)
		printSkillUsage(stderr)
		return 2
	}
	for i := 1; i < len(args); i++ {
		switch args[i] {
		case "--workspace":
			if i+1 >= len(args) {
				return missingValue(args[i])
			}
			workspace = args[i+1]
			i++
		case "--skills-dir":
			if i+1 >= len(args) {
				return missingValue(args[i])
			}
			skillsDir = args[i+1]
			i++
		case "--lock":
			if i+1 >= len(args) {
				return missingValue(args[i])
			}
			lockPath = args[i+1]
			i++
		case "-h", "--help":
			printSkillUsage(stdout)
			return 0
		default:
			if strings.HasPrefix(args[i], "--workspace=") {
				workspace = strings.TrimPrefix(args[i], "--workspace=")
			} else if strings.HasPrefix(args[i], "--skills-dir=") {
				skillsDir = strings.TrimPrefix(args[i], "--skills-dir=")
			} else if strings.HasPrefix(args[i], "--lock=") {
				lockPath = strings.TrimPrefix(args[i], "--lock=")
			} else {
				fmt.Fprintf(stderr, "unknown skill flag %q\n", args[i])
				printSkillUsage(stderr)
				return 2
			}
		}
	}
	if workspace == "" {
		wd, err := os.Getwd()
		if err != nil {
			fmt.Fprintf(stderr, "skill error: resolve workspace: %v\n", err)
			return 1
		}
		workspace = wd
	}
	enc := json.NewEncoder(stdout)
	enc.SetIndent("", "  ")
	switch sub {
	case "lock":
		lock, err := orchestrator.WriteSkillLock(workspace, skillsDir, lockPath)
		if err != nil {
			fmt.Fprintf(stderr, "skill lock error: %v\n", err)
			return 1
		}
		if err := enc.Encode(lock); err != nil {
			fmt.Fprintf(stderr, "skill lock encode error: %v\n", err)
			return 1
		}
		return 0
	case "verify":
		if err := orchestrator.VerifySkillLock(context.Background(), workspace, lockPath); err != nil {
			if errors.Is(err, orchestrator.ErrSkillHashMismatch) {
				fmt.Fprintf(stderr, "ERR_SKILL_HASH_MISMATCH: %v\n", err)
			} else {
				fmt.Fprintf(stderr, "skill verify error: %v\n", err)
			}
			return 1
		}
		st := orchestrator.SkillLockStatusWithLock(context.Background(), workspace, lockPath)
		if err := enc.Encode(st); err != nil {
			fmt.Fprintf(stderr, "skill verify encode error: %v\n", err)
			return 1
		}
		return 0
	case "status":
		st := orchestrator.SkillLockStatusWithLock(context.Background(), workspace, lockPath)
		if err := enc.Encode(st); err != nil {
			fmt.Fprintf(stderr, "skill status encode error: %v\n", err)
			return 1
		}
		return 0
	default:
		fmt.Fprintf(stderr, "unknown skill subcommand %q\n", sub)
		printSkillUsage(stderr)
		return 2
	}
}
