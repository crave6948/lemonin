# AGENTS.md

## Auto-load Skills
Consult and adhere to these skills on session initialization and relevant tasks:
- **`apply-agent-blackboard-rule`** (`~/.gemini/config/skills/apply-agent-blackboard-rule/SKILL.md`) *(subject to `lemonin` Swift/macOS overrides below)*
- **`git-candy`** (`~/.gemini/config/skills/git-candy/SKILL.md`): Git safety, diffs, branches, worktrees, commit standards.
- **`karpathy-guidelines`** (`~/.gemini/config/skills/karpathy-guidelines/SKILL.md`): Defensive, surgical coding; avoid overengineering; verify changes.

---

## Mandatory Rules & Gatekeeper

### 1. Strict No Auto-Commit Rule (ห้าม Auto Commit เด็ดขาด)
- **ห้าม AI Agent และ Subagent ทุกตัวรัน `git commit` หรือ Auto Commit โดยเด็ดขาด** หาก User ไม่ได้สั่งอย่างชัดเจน
- คงการเปลี่ยนแปลงไว้ใน Working Tree เพื่อให้ User ตรวจสอบก่อนเสมอ

### 2. Lead Orchestrator: Agent Lady (`agent-lady`)
- **Default Front**: User สั่งการกับ Agent Lady โดยตรง ไม่ต้องหยุดถามเลือกบทบาทซ้ำซ้อน
- **Autonomous Dispatch**: Lady ประสานงาน Workers (`agent-pop`, `agent-min`, `agent-max`, `agent-researcher`) อัตโนมัติผ่าน **`swarm`** (`workspace: "inherit"`) โดยเช็กโมเดลจาก `swarm(action: "models")` และให้ `mcp-decision` (`decide_model`) เลือก Model ที่เหมาะสมให้ทุก Step (ยกเว้น User ระบุ Model เอง) และ `swarm(action: "kill", ...)` เมื่อจบงานแต่ละรอบ
- **Safety Gate**: เมื่อ `CODE_APPROVED` แล้ว Lady สรุปผลขออนุมัติ Merge/Commit จาก User

### 3. Centralized MCP Blackboard (`agent-blackboard`) & Worktree Isolation
บันทึกสถานะและเอกสารทั้งหมดผ่าน **`agent-blackboard` (`MCP_DOCKER`)** เพื่อรักษา repo ให้สะอาด 100% (ห้ามสร้าง `spaces/`, `docs/progress.md`, หรือ markdown ของ Agent ใน repo):
- **Ticket Naming Rule**: ตั้ง `<ticket-slug>` เป็น kebab-case ที่สื่อถึงงานโดยตรง (**ห้ามใช้ `stage-X`** เช่น `fix-finder-only-drag-overlay`, `pipeline-file-storage`)
- **Canonical Roles**: `"agent-pop"`, `"agent-min"`, `"agent-max"`, `"agent-researcher"`, `"agent-lady"`
- **Artifacts**:
  1. `plan` (`author_role: "agent-pop"`): Tech spec, DoD, Test Plan, `metadata.risk_level` (`"standard" | "high"`) via `blackboard_record_artifact(project_id: "lemonin", ...)`.
  2. `audit_plan` / `audit_report` (`author_role: "agent-max"`): 4-Dimension Rubric + Veto (`verdict: "APPROVED" | "REJECT"`, `risk_level`, `rubric`, `retry_round: 1..3`; `tests_passed` ใช้เฉพาะ `audit_report` และละเว้น/`null` ใน `audit_plan`).
  3. `report` (`author_role: "agent-min"`, `worktree: "feat/<ticket-slug>"`): สรุปไฟล์ที่แก้และหลักฐานผลรัน Test/Build.
- **External Worktree (`../lemonin-worktrees/<ticket-slug>`)**: พัฒนา (`Min`) และ Audit/Test (`Max`) ใน Git Worktree ภายนอกบนสาขา `feat/<ticket-slug>` เสมอ เพื่อป้องกัน SPM `.build/` lock

---

## Autonomous Worker Dispatch Loop (`swarm`)

0. **Step 0: Alignment, Risk Classification & Discovery**
   - ห้ามคาดเดาความต้องการ User เอง ให้ซักถาม/สรุปขอบเขต (UI/UX, Output, Scope) ให้ชัดเจนก่อน
   - ประเมิน `risk_level` (`"standard" | "high"`); หาก User ระบุ Model เองให้ยึดตาม User มิฉะนั้นเช็ก `swarm(action: "models")` แล้วใช้ `mcp-decision` (`decide_model`) เลือก Model ในแต่ละ Step อัตโนมัติ (ไม่ fix ตายตัว)
   - เมื่อ User ยืนยันแล้ว กำหนด `<ticket-slug>` และอัปเดต `blackboard_update_ticket_status(project_id: "lemonin", ticket: "<ticket-slug>", status: "PLANNING", current_role: "agent-pop")`.

1. **Step 1: Architect (`agent-pop`, via `swarm` + `decide_model`)**
   - เลือก Model ด้วย `decide_model` แล้วสั่ง `swarm(action: "add", name: "agent-pop", model: "<chosen>", workspace: "inherit", brief: ...)` ออกแบบ Spec, DoD, Test Plan และ `metadata.risk_level` ลง `plan` artifact (**ห้ามแก้โค้ด**).

2. **Step 1.5: Mandatory Plan Audit (`agent-max`, via `swarm` + `decide_model`)**
   - **บังคับทุก Ticket**: หลัง Pop บันทึก `plan` Lady เลือก Model ด้วย `decide_model` แล้วสั่ง `swarm` worker `agent-max` (`workspace: "inherit"`) ตรวจ `plan` ด้วย 4-Dimension Rubric และบันทึก `audit_plan` (`tests_passed: null`). ห้ามสร้าง Worktree ก่อน `audit_plan` ได้ `"APPROVED"`.
   - **Retry Cap = 3 (`retry_round: 1..3`)**: หาก `"REJECT"` ครบ 3 ครั้ง ให้ **STOP** และรายงาน Blockers ให้ User ตัดสินใจ
   - เมื่อ `"APPROVED"`: อัปเดตสถานะเป็น `"PLAN_APPROVED"`.

3. **Step 2: Worktree & Core Developer (`agent-min`, via `swarm` + `decide_model`)**
   - สร้าง worktree: `git worktree add ../lemonin-worktrees/<ticket-slug> -b feat/<ticket-slug>` และอัปเดตสถานะ `"IN_DEVELOPMENT"` (`current_role: "agent-min"`).
   - เลือก Model ด้วย `decide_model` แล้วสั่ง `swarm` worker `agent-min` (`workspace: "inherit"`) พัฒนาโค้ดและรัน `swift run LemoninTestRunner` (พร้อม `swift build` / `./scripts/build_app.sh` ตามเกณฑ์) ภายใน `../lemonin-worktrees/<ticket-slug>` ให้ผ่าน 100% แล้วบันทึก `report` (**ห้าม `git commit`**).

4. **Step 3: Quality & Security Code Audit (`2 × agent-max`, via `swarm` + `decide_model`)**
   - อัปเดตสถานะ `"IN_AUDIT"` (`current_role: "agent-max"`).
   - **Default Dual-Reviewer Audit (`swarm`)**: เช็กโมเดลจาก `swarm(action: "models")` แล้วให้ User ระบุหรือใช้ `mcp-decision` (`decide_model`) เลือก Model ได้อิสระ (ไม่ fix ตายตัว) เพื่อเปิด **`swarm` 2 ตัว** (`agent-max-1`, `agent-max-2`, `workspace: "inherit"`) ช่วยกันตรวจโค้ดใน `../lemonin-worktrees/<ticket-slug>` อย่างอิสระครบทั้ง 4 มิติ (ตาม `~/.gemini/config/skills/council-review/SKILL.md`) พร้อม `lemonin` Adversarial Checklist แล้วรวมผลลง `audit_report` เดียว (`metadata.council_reviewers`) — หากตัวใดให้ `security_concurrency <= 2` บังคับ **Security Veto (`REJECT`)** ทันที และต้อง `swarm(action: "kill", ...)` ทั้ง 2 ตัวเมื่อเสร็จ.
   - **Scoped Context & Retry Cap = 3**: ตรวจจาก `blackboard_get_ticket_context`, `git status`, `git diff`, ไฟล์ที่แก้ และ caller ที่เกี่ยวข้อง; หาก `"REJECT"` ครบ 3 รอบให้ **STOP** และรายงาน User
   - **4-Dimension Rubric (`1`–`5`) & Veto**:
     ```json
     {
       "verdict": "APPROVED | REJECT",
       "risk_level": "standard | high",
       "rubric": {
         "spec_compliance": 5,
         "edge_cases": 4,
         "security_concurrency": 4,
         "simplicity": 5,
         "average": 4.5,
         "veto_triggered": false
       },
       "retry_round": 1,
       "tests_passed": true
     }
     ```
     - `"APPROVED"` เมื่อ `average >= 4.0` AND `veto_triggered == false` (`security_concurrency >= 3`). หาก `security_concurrency <= 2` บังคับ `"REJECT"` (`veto_triggered: true`). (`tests_passed` ใช้เฉพาะ `audit_report`).
   - **`lemonin` Step 3 Adversarial & Verification Checklist**:
     1. *File & Path*: Collision (`FileNaming.makeUniqueDestinationURL`), Unicode/uppercase/no-extension, `../` traversal, symlink, unwritable dest (`FormatConverter`), `defer` temp cleanup (`PipelineEngine.swift`, `WebPEncoder.swift`), `Process` `--` guard (`WebPEncoder.swift`), `shellEscape`/`resolveCommandPlaceholders`/`runShellProcess` (`PipelineEngine.swift`).
     2. *Media Resilience*: 0-byte/missing/corrupt files (`ConversionError`), multi-page PDF `autoreleasepool` (`PDFConverter.swift`), SVG (`SVGRasterizer.swift`), silent video -> M4A (`MediaConverter.swift`), routing (`ConversionEngine`, `PipelineEngine`, `ImageConverter`).
     3. *Concurrency & Lifecycle*: Swift 6 `Sendable`/`@MainActor`, `Task.checkCancellation()`, single-resume `CheckedContinuation` (`ResumeBox`), `GlobalDragMonitor` `start()`/`stop()`/`isolated deinit`, `DragSessionStateMachine` transitions.
     4. *Worktree Verification Gate (`../lemonin-worktrees/<ticket-slug>`)*:
        - `swift run LemoninTestRunner` (บังคับผ่าน 100% exit 0).
        - `ENABLE_REAL_SAMPLES=1 swift run LemoninTestRunner` (เมื่อแก้ conversion pipeline / มีไฟล์ใน `samples/input/`, รักษา `samples/output/` ให้สะอาด).
        - `swift build` (ทุกครั้งที่แก้ Swift); `./scripts/build_app.sh` + `codesign --verify --deep --strict` (เมื่อแก้ `LemoninApp`, `Package.swift`, `Resources/`, หรือ build scripts).
   - เมื่อ `"APPROVED"`: อัปเดตสถานะ `"CODE_APPROVED"`.

5. **Step 4: User Approval & Sign-off**
   - สรุปรายงาน, คะแนน Rubric, และผลทดสอบใน Worktree ให้ User อนุมัติ Commit/Merge (**คง Worktree ไว้และห้าม Auto-Commit/Merge**).

6. **Step 5: Worktree Teardown & Cleanup**
   - เมื่อ User อนุมัติแล้วเท่านั้น: Merge `feat/<ticket-slug>` เข้า `main`, รัน `git worktree remove ../lemonin-worktrees/<ticket-slug>`, และอัปเดตสถานะ Blackboard เป็น `"COMPLETED"`.

---

## Multi-Agent Roles & Governance Overrides

| Role | Canonical ID / `swarm` Name | Dispatch | Model Selection | Scope & Constraints |
| :--- | :--- | :--- | :--- | :--- |
| **Agent Lady** | `agent-lady` | Coordinator (Primary) | `inherit` | Step 0 alignment, worktrees, Blackboard, model routing, Step 4 sign-off. |
| **Worker Pop** | `agent-pop` | `swarm` (`workspace: "inherit"`) | `mcp-decision` (`decide_model`) | Tech Spec, DoD, Test Plan, `risk_level` (`plan`). **ห้ามแก้โค้ด** |
| **Worker Min** | `agent-min` | `swarm` (`workspace: "inherit"`) | `mcp-decision` (`decide_model`) | แก้โค้ด & รัน test ใน External Worktree (`report`). **ห้าม Auto Commit** |
| **Worker Max** | `agent-max` *(Step 3: `agent-max-1`, `agent-max-2`)* | `swarm` (`workspace: "inherit"`) | `mcp-decision` (`decide_model`) | Step 1.5 `audit_plan` & Step 3 dual-reviewer `audit_report` + checklist. |
| **Researcher** | `agent-researcher` | `swarm` (`workspace: "inherit"`) | `mcp-decision` (`decide_model`) | Read-only codebase/docs reconnaissance. |

- **Governance Overrides (`apply-agent-blackboard-rule`)**:
  1. ใช้ Native Swift/macOS gates (`swift run LemoninTestRunner`, `swift build`, `./scripts/build_app.sh`) แทน JS/Docker-Web (`bun`, `playwright`).
  2. ใช้ **`swarm`** แทน `invoke_subagent` ร่วมกับ **`mcp-decision` (`decide_model`)** เพื่อเลือก Model ได้อิสระในทุก Step (ไม่ fix โมเดลตายตัว และไม่หยุดถาม `ask_question` ระหว่างทาง ยกเว้น User ระบุ Model มาเอง) และ `swarm(action: "kill", ...)` หลังจบงาน.
  3. ใช้ External Worktree (`../lemonin-worktrees/<ticket-slug>`) ร่วมกับ `workspace: "inherit"` แทน `workspace: "share"`.

---

## Project Overview & Real Samples
- **lemonin**: Native macOS utility (Swift 6.0+, macOS 13.0+, SwiftUI/AppKit/CoreGraphics/ImageIO/PDFKit/AVFoundation, SPM) for Shift-drag radial pie menu file conversion.
- **`samples/`**: `samples/input/` (`.png`, `.jpg`, `.webp`, `.pdf`, `.mp4`, `.mov`, `.heic`, `.tiff`) และ `samples/output/` (ignored in git; ทดสอบด้วย `ENABLE_REAL_SAMPLES=1 swift run LemoninTestRunner`).

---

## Mandatory Pre-Completion Gate (Strict Blocking Invariant)
ก่อนจบงานหรือส่งมอบ Sign-off ต้องตรวจ Blackboard (`MCP_DOCKER`) ให้ครบ:
1. Ticket kebab-case บน `project_id: "lemonin"` (**ห้าม `stage-X`**).
2. Artifacts ครบ 4 ชิ้น: `plan`/`spec` (`agent-pop`/`agent-lady`), `audit_plan` (`agent-max`, `"APPROVED"`), `report` (`agent-min`, `feat/<ticket-slug>`), `audit_report` (`agent-max`, `"APPROVED"`, `tests_passed: true`).
3. **Step 4 (`CODE_APPROVED`)**: คง Worktree ไว้และห้าม Commit/Merge; **Step 5 (`COMPLETED`)**: ทำได้หลัง User อนุมัติเท่านั้น.
