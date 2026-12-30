# Ceremonies

> Team meetings that happen before or after work.

## Design Review

| Field | Value |
|-------|-------|
| **Trigger** | auto |
| **When** | before |
| **Condition** | work involving 2+ members, or a new persona, secret backend or platform layer |
| **Facilitator** | Mal |
| **Participants** | all-relevant |
| **Time budget** | focused |
| **Enabled** | ✅ yes |

**Agenda:**
1. Review the task and requirements
2. Agree which layer (base, platform, backend, persona) each setting belongs in
3. Check the effect on macOS, Windows, WSL / Linux and Coder
4. Decide how it is tested without touching the real machine
5. Assign one owner per file

---

## Retrospective

| Field | Value |
|-------|-------|
| **Trigger** | auto |
| **When** | after |
| **Condition** | test failure on a PR, or reviewer rejection |
| **Facilitator** | Mal |
| **Participants** | all-involved |
| **Time budget** | focused |
| **Enabled** | ✅ yes |

**Agenda:**
1. What happened? (facts only)
2. Root cause
3. What should change? Record it as a decision
