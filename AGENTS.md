# AGENTS.md

## Auto-load Skills
Consult and adhere to these skills on session initialization and relevant tasks:
- **`git-candy`** (`~/.gemini/config/skills/git-candy/SKILL.md`): Git safety, diffs, branches, worktrees, Conventional Commits & PR titles.
- **`karpathy-guidelines`** (`~/.gemini/config/skills/karpathy-guidelines/SKILL.md`): Defensive, surgical coding; avoid overengineering; verify changes.

---

## Mandatory Rules & Guardrails

### 1. GitHub Feature PR & `gh` CLI Boundaries (GitHub Free Plan)
- **Allowed**:
  - `git commit` (Conventional Commits) on non-`main` branches (`<type>/<slug>` such as `feat/`, `fix/`, `refactor/`, `chore/`, `docs/`).
  - `git push -u origin <type>/<slug>` (non-`main` only; `--force-with-lease` on own feature branch only when rebasing onto `origin/main`).
  - `gh pr create --draft`, `gh pr edit`, `gh pr view`, `gh pr comment`, and **`gh pr ready` only after Local Verification Gates + Audit pass 100%**.
- **Strictly Forbidden (Hard Stop)**:
  - Pushing directly to `main` (`git push origin main`) or raw `git push --force`.
  - Merging or closing PRs (`gh pr merge`, `gh pr close`) — **only the User merges PRs on GitHub**.
  - Destructive repo operations (`gh repo`, `gh secret`, `gh release`).
- **Pre-Push Hygiene Gate**: Before every `git push`, inspect `git status` and `git diff --cached` to ensure no `.env`, credentials, signing material, `.build/`, `samples/output/`, or stray agent markdown files are included.
- **Local `main` Protection**: `.githooks/pre-push` (`git config core.hooksPath .githooks`) blocks accidental pushes to `main` across the main repo and all linked worktrees.

### 2. Zero-Pollution & Clean PR Policy
- Keep the repository 100% clean: never commit `spaces/`, `docs/progress.md`, or internal agent scratch markdown.
- **Human-Friendly PRs**: Use `.github/pull_request_template.md` and write concise, readable PR descriptions for a normal user. Do **not** dump raw internal specs, verbose test logs, or audit rubric JSON into the PR body (keep audit/verification details in the chat summary if needed).

### 3. Lead Orchestrator (`agent-lady`) & Model Routing
- **Default Front**: User interacts directly with Agent Lady (`agent-lady`).
- **Autonomous Dispatch (`swarm`)**: Spawn workers (`agent-pop`, `agent-min`, `agent-max`, `agent-researcher`) with `workspace: "inherit"`. Unless the User specifies a model, check `swarm(action: "models")` and use `mcp-decision` (`decide_model`) to pick the most cost-effective model for each worker. Always `swarm(action: "kill", ...)` when a worker finishes.

---

## Risk-Tiered Feature PR Workflow

0. **Step 0: Alignment & Risk Classification**
   - Clarify scope, UI/UX, and expected output with the User before coding (never guess requirements).
   - Classify `risk_level`:
     - **`standard`**: Routine features, UI tweaks, isolated bugfixes, docs.
     - **`high`**: Changes touching `PipelineEngine` / shell execution, `WebPEncoder` / subprocesses, Swift 6 concurrency / `GlobalDragMonitor`, path/symlink/file deletion, `codesign` / build scripts, or cross-module architecture.
   - Choose a descriptive kebab-case branch name: `<type>/<slug>` (e.g., `fix/finder-only-drag-overlay`, `feat/pipeline-file-storage`).

1. **Step 1: External Worktree Isolation**
   - Always branch from up-to-date `origin/main` in an external worktree to avoid SPM `.build/` lock contention:
     ```bash
     git fetch origin
     git worktree add ../lemonin-worktrees/<slug> -b <type>/<slug> origin/main
     ```

2. **Step 1.5: Plan & Plan Audit (`high`-risk only)**
   - Skip for `standard` tickets.
   - For `high`-risk tickets: `agent-pop` drafts the tech spec, DoD, and test plan (no code edits) → `agent-max` audits the plan against the 4-Dimension Rubric (Retry Cap = 3; if rejected 3 times, **STOP** and escalate blockers to User).

3. **Step 2: Development & Local Verification (`agent-min`)**
   - Implement changes inside `../lemonin-worktrees/<slug>` and pass all applicable **Local Verification Gates** (see below).
   - You may push commits to `<type>/<slug>` and open a Draft PR (`gh pr create --draft`) while iterating.

4. **Step 3: Quality & Security Code Audit (`agent-max`)**
   - **`standard`**: 1 independent `agent-max` reviewer checks `git status`, `git diff`, changed files, and callers against the 4-Dimension Rubric + `lemonin` Adversarial Checklist.
   - **`high`**: **Dual-Reviewer Council** (`agent-max-1`, `agent-max-2`, per `~/.gemini/config/skills/council-review/SKILL.md`) independently review the full scoped diff and combine scores.
   - **4-Dimension Rubric (`1`–`5`) & Security Veto**:
     - Dimensions: `spec_compliance`, `edge_cases`, `security_concurrency`, `simplicity`.
     - **PASS**: `average >= 4.0` AND `security_concurrency >= 3`.
     - **Security Veto**: If any reviewer scores `security_concurrency <= 2`, verdict is mandatory `REJECT`.
     - **Retry Cap = 3**: If rejected 3 rounds, **STOP** and report blockers to User.
   - Kill all audit swarm workers immediately after recording findings.

5. **Step 4: PR Ready & Review Loop**
   - Rebase onto `origin/main` if `main` has moved, re-run Local Verification Gates, pass the **Pre-Push Hygiene Gate**, push `<type>/<slug>`, and create/update the PR (marking `gh pr ready` once Local Gates + Audit pass 100%).
   - Share the PR URL and a brief summary with the User.
   - If the User requests changes on GitHub, apply fixes in the same worktree, re-verify locally, and push follow-up commits.

6. **Step 5: Post-Merge Sync & Worktree Teardown**
   - After the User clicks **Squash and merge** on GitHub:
     ```bash
     git fetch origin --prune
     git checkout main && git merge --ff-only origin/main
     git worktree remove ../lemonin-worktrees/<slug>
     git branch -d <type>/<slug>
     ```

---

## `lemonin` Adversarial & Local Verification Checklist

*(No GitHub Actions CI yet — all verification runs locally on macOS.)*

1. **File & Path Safety**: Collision handling (`FileNaming.makeUniqueDestinationURL`), Unicode/uppercase/no-extension filenames, `../` traversal, symlink resolution, unwritable destination (`FormatConverter`), `defer` temp cleanup (`PipelineEngine.swift`, `WebPEncoder.swift`), `Process` `--` argument guard (`WebPEncoder.swift`), `shellEscape`/`resolveCommandPlaceholders`/`runShellProcess` (`PipelineEngine.swift`).
2. **Media Resilience**: 0-byte/missing/corrupt files (`ConversionError`), multi-page PDF `autoreleasepool` (`PDFConverter.swift`), SVG (`SVGRasterizer.swift`), silent video → M4A (`MediaConverter.swift`), format routing (`ConversionEngine`, `PipelineEngine`, `ImageConverter`).
3. **Concurrency & Lifecycle**: Swift 6 `Sendable`/`@MainActor`, `Task.checkCancellation()`, single-resume `CheckedContinuation` (`ResumeBox`), `GlobalDragMonitor` `start()`/`stop()`/`isolated deinit`, `DragSessionStateMachine` transitions.
4. **Local Verification Gates (inside `../lemonin-worktrees/<slug>`)**:
   - `swift run LemoninTestRunner` (mandatory, exit 0).
   - `ENABLE_REAL_SAMPLES=1 swift run LemoninTestRunner` (when touching conversion pipeline / when `samples/input/` has files; keep `samples/output/` clean).
   - `swift build` (whenever Swift sources change).
   - `./scripts/build_app.sh` + `codesign --verify --deep --strict` (when touching `LemoninApp`, `Package.swift`, `Resources/`, or build scripts).

---

## Multi-Agent Roles

| Role | `swarm` Name | Scope & Constraints |
| :--- | :--- | :--- |
| **Agent Lady** | `coordinator` | Step 0 alignment, risk tiering, worktrees, model routing, PR handoff & Step 5 teardown. |
| **Worker Pop** | `agent-pop` | `high`-risk Tech Spec, DoD, Test Plan. **No code edits.** |
| **Worker Min** | `agent-min` | Code implementation, local verification, and feature-branch commits in external worktree. |
| **Worker Max** | `agent-max` *(Council: `agent-max-1`, `agent-max-2`)* | `high`-risk plan audit & code/security audit (single for `standard`, dual council for `high`). |
| **Researcher** | `agent-researcher` | Read-only codebase/docs reconnaissance. |

---

## Project Overview & Real Samples
- **lemonin**: Native macOS utility (Swift 6.0+, macOS 13.0+, SwiftUI/AppKit/CoreGraphics/ImageIO/PDFKit/AVFoundation, SPM) for Shift-drag radial pie menu file conversion.
- **`samples/`**: `samples/input/` (`.png`, `.jpg`, `.webp`, `.pdf`, `.mp4`, `.mov`, `.heic`, `.tiff`) and `samples/output/` (gitignored; test via `ENABLE_REAL_SAMPLES=1 swift run LemoninTestRunner`).
