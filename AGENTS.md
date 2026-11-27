# AGENTS.md

## Auto-load Skills
Consult and adhere to these skills on session initialization and relevant tasks:
- **`git-candy`** (`~/.gemini/config/skills/git-candy/SKILL.md`): Git safety, diffs, branches, worktrees, Conventional Commits & PR titles.
- **`karpathy-guidelines`** (`~/.gemini/config/skills/karpathy-guidelines/SKILL.md`): Defensive, surgical coding; avoid overengineering; verify changes.

---

## Workflow Philosophy (Single-Agent Default)
- **One warm agent, no swarm ceremony**: Work directly in a single session on a regular feature branch to keep Swift's `.build/` cache warm. Only use `git worktree` when actively working on multiple branches in parallel.
- **Pull-based reviews only**: Do not auto-spawn reviewer/planner/worker agents. Run `/ponytail-review` or `/council-review` only when the User explicitly asks or invokes them (e.g., for risky shell/concurrency changes).
- **Deterministic gates over LLM checks**: Encode edge cases as automated tests and verify via `./scripts/verify.sh`.

---

## Git & GitHub PR Guardrails (GitHub Free Plan)
- **Allowed**:
  - `git commit` (Conventional Commits) on non-`main` branches (`<type>/<slug>` such as `feat/`, `fix/`, `refactor/`, `chore/`, `docs/`).
  - `git push -u origin <type>/<slug>` (`--force-with-lease` on own feature branch only when rebasing onto `origin/main`).
  - `gh pr create --draft`, `gh pr edit`, `gh pr view`, `gh pr comment`, and `gh pr ready` after local verification passes.
- **Strictly Forbidden (Hard Stop)**:
  - Pushing directly to `main` (`git push origin main`) or raw `git push --force`.
  - Merging or closing PRs (`gh pr merge`, `gh pr close`) — **only the User merges PRs on GitHub**.
  - Destructive repo operations (`gh repo`, `gh secret`, `gh release`).
- **Hygiene & Clean PRs**:
  - Before every `git push`, inspect `git status` and `git diff --cached` so no `.env`, credentials, signing material, `.build/`, `dist/`, `samples/output/`, `spaces/`, or agent scratch markdown are committed.
  - Use `.github/pull_request_template.md` with concise, human-friendly PR descriptions (no raw internal dumps or verbose logs).
  - Local `main` protection: `.githooks/pre-push` (`git config core.hooksPath .githooks`) blocks accidental pushes to `main`.

---

## Feature PR Steps
1. **Align**: Clarify ambiguous requirements first. For non-trivial or risky changes, share a brief bullet plan before editing.
2. **Branch**:
   ```bash
   git fetch origin
   git checkout -b <type>/<slug> origin/main
   ```
3. **Implement & Verify**: Make surgical edits, add/update tests, and run local verification *(no GitHub Actions CI yet)*:
   - Default (always): `./scripts/verify.sh` (`swift build` + `LemoninTestRunner` + git hygiene check)
   - Conversion pipeline changes: `./scripts/verify.sh --samples` (also runs `ENABLE_REAL_SAMPLES=1` and cleans `samples/output/`)
   - `LemoninApp`, `Package.swift`, `Resources/`, or build scripts: `./scripts/verify.sh --app` (builds and `codesign --verify --deep --strict` verifies both `dist/Lemonin.app` and `dist/Lemonin Test.app`)
   - Full sweep: `./scripts/verify.sh --all`
4. **PR & Post-Merge Sync**: Rebase onto `origin/main` if needed, re-verify, push `<type>/<slug>`, and open/ready the PR. After the User clicks **Squash and merge** on GitHub:
   ```bash
   git fetch origin --prune
   git checkout main && git merge --ff-only origin/main
   git branch -d <type>/<slug>
   ```

---

## Danger-Zone Checklist (Self-Check & Test Targets)
When touching these areas, verify invariants and cover them with tests (and consider `/ponytail-review` or `/council-review` if requested):
1. **File & Path Safety**: Collision handling (`FileNaming.makeUniqueDestinationURL`), Unicode/uppercase/no-extension filenames, `../` traversal, symlink resolution, unwritable destination (`FormatConverter`), `defer` temp cleanup (`PipelineEngine.swift`, `WebPEncoder.swift`), `Process` `--` arg guard (`WebPEncoder.swift`), `shellEscape`/`resolveCommandPlaceholders`/`runShellProcess` (`PipelineEngine.swift`).
2. **Media Resilience**: 0-byte/missing/corrupt files (`ConversionError`), multi-page PDF `autoreleasepool` (`PDFConverter.swift`), SVG (`SVGRasterizer.swift`), silent video → M4A (`MediaConverter.swift`), format routing (`ConversionEngine`, `PipelineEngine`, `ImageConverter`).
3. **Concurrency & Lifecycle**: Swift 6 `Sendable`/`@MainActor`, `Task.checkCancellation()`, single-resume `CheckedContinuation` (`ResumeBox`), `GlobalDragMonitor` `start()`/`stop()`/`isolated deinit`, `DragSessionStateMachine` transitions.

---

## Project Overview
- **lemonin**: Native macOS utility (Swift 6.0+, macOS 13.0+, SwiftUI/AppKit/CoreGraphics/ImageIO/PDFKit/AVFoundation, SPM) for Shift-drag radial pie menu file conversion.
- **App Bundles (`./scripts/build_app.sh`)**: Default builds `dist/Lemonin.app` (`com.arako.lemonin`, `AppIcon.icns`, `Application Support/Lemonin`). Pass `--test` to build an isolated `dist/Lemonin Test.app` (`com.arako.lemonin.test`, `AppIconTest.icns`, `[T]` menu bar icon badge, separate `UserDefaults`, `Application Support/Lemonin Test`, and separate macOS TCC permissions via `AppIdentity`) for safe side-by-side manual testing.
- **`samples/`**: `samples/input/` (real local media fixtures) and `samples/output/` (gitignored; exercised via `./scripts/verify.sh --samples`).
