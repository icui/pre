---
name: plan
description: Read and revise the workspace's project plan (goal, steps with completion checks, decisions, open questions, log) through Pre's plan tools.
---

The project plan is structured data that you reach only through the `pre` MCP tools. Never read or write the plan's JSON files directly, and never reply with a whole rewritten plan.

1. Read first: `plan_summary` for the goal and steps, `plan_get_step` for one step's detail, `plan_get_current_state` for the next action, `plan_list` for decisions, open questions, docs or log entries.
2. Change it with `plan_submit`: a one-line `summary` and a list of small typed operations, for example
   `{"op": "addStep", "title": "…", "instruction": "…", "completionCheck": "How to tell it works"}`,
   `{"op": "setStepStatus", "id": "3", "status": "done"}`,
   `{"op": "addDecision", "title": "…", "body": "…"}`,
   `{"op": "addLogEntry", "title": "…", "stepIDs": ["3"], "body": "What changed and how it was checked"}`.
   Place a step directly with `{"op":"addStep","title":"…","afterStepID":"3"}`. Both `addStep` and `moveStep` accept one of `beforeStepID`, `afterStepID`, or `position` (`"first"` or `"last"`). Omit placement on `addStep` to append.
   Touch only what the request needs. Keep steps small, ordered by priority, each with a completion check.
3. Inside Pre, `plan_submit` only proposes: the person accepts or rejects each operation. A proposal changes no files, so use it in read-only and plan modes as well. In your reply, say briefly what you proposed and ask any open questions.
