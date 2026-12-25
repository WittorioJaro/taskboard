# Local agent access (`taskboard-cli`)

`taskboard-cli` lets an agent running **on the same Mac** read and edit
taskboard directly. It works on the Mac app's own data file, so there is no
Firebase account, API key, grant, or network round trip. Changes appear in the
open app within about 2 seconds. If sync is enabled, the app forwards them to
the iPhone PWA as usual.

For an agent on a different machine, use the Firebase-based
[`taskboard-agent.py`](./remote-agent-access.md) instead.

## Install

Requirements: macOS with the system `python3` (3.9+). Nothing else is needed.

```bash
mkdir -p ~/.local/bin
ln -sf /Applications/taskboard.app/Contents/Resources/taskboard-cli ~/.local/bin/
taskboard-cli boards                                             # smoke test
```

`~/.local/bin` must be on the agent's `PATH`. If it isn't, give the agent the
full path (`~/.local/bin/taskboard-cli`) instead. Because the link points into
the app, updating taskboard updates the tool too.

## Point your agent at it

Paste this into the agent's instructions (system prompt, `AGENTS.md`,
`CLAUDE.md`, or similar):

> You can manage my tasks in taskboard with the `taskboard-cli` command.
> Before your first use in a session, run `taskboard-cli guide` and follow it.
> `taskboard-cli` coordinates writes automatically with the running Mac app via
> the shared `boards.json.lock` lock and atomic saves, so it is safe to run
> write commands directly without stopping for concurrent-edit checks. Always
> list tasks first and copy exact task ids from the output; never guess ids,
> and never edit `boards.json` directly. Every command replies with JSON. If
> `"ok"` is false, read `"hint"` and fix the command. Only delete tasks when I
> explicitly ask. After changing anything, tell me briefly what you changed.

`taskboard-cli guide` prints the full agent guide: concepts, concurrency and
locking guarantees, the JSON output contract, every command, and a worked
example. It's the single source of truth for agents, so it never drifts from
the tool.

## Task queue

The tray button in the Mac and web apps queues a task for an agent. `claim` takes
the longest-waiting one, moves it to Running, and prints its project and image
files. The Queue tab shows it as working until `finish`. Two agents never get the same task. The app downloads images added on
other devices; `claim` waits up to 30 seconds for any that are still on the way.

To have an agent work through the queue, add this to its instructions:

> Run `taskboard-cli claim`. If `task` is null, stop. Otherwise work in the task's
> project folder, treat `title` as the request, and open every attachment that has
> a path. When the work is done, run `taskboard-cli finish TASK_ID`. If you cannot
> do it, run `taskboard-cli release TASK_ID`, tell me why, and stop. Then claim the
> next task.

If an agent stops partway, its task stays in Running. Click the tray button on it,
or run `release`, to queue it again.

## Commands at a glance

| Goal | Command |
| --- | --- |
| List boards | `taskboard-cli boards` |
| List open tasks | `taskboard-cli tasks [--board NAME] [--lane todo\|running\|done] [--search TEXT] [--all]` |
| One task | `taskboard-cli show TASK_ID` |
| Today's plan | `taskboard-cli today` |
| Deadlines, earliest first | `taskboard-cli deadlines` |
| Add a task | `taskboard-cli add-task --board NAME --title "…" [--due DATE] [--lane LANE] [--today]` |
| Rename | `taskboard-cli rename TASK_ID "New title"` |
| Set / clear a deadline | `taskboard-cli deadline TASK_ID DATE` / `… none` |
| Change lane | `taskboard-cli lane TASK_ID todo\|running\|done` |
| Move to another board | `taskboard-cli move TASK_ID --board NAME` |
| Tick off / undo | `taskboard-cli complete TASK_ID` / `taskboard-cli reopen TASK_ID` |
| Delete | `taskboard-cli delete-task TASK_ID --confirm` |
| Plan for today | `today-add TASK_ID`, `today-remove TASK_ID`, `today-set ID1 ID2 …` (each takes `--date`) |
| Work through the queue | `queue`, `claim [TASK_ID]`, `finish TASK_ID`, `release TASK_ID` |
| Boards | `add-board "Name"`, `rename-board "Old" "New"` |

Input conveniences, chosen so weaker models rarely get them wrong:

- **Task ids**: the full UUID, or any unique prefix of 4+ characters. The first
  8 characters are always enough in practice.
- **Boards**: the title in any letter case, or the board id.
- **Dates**: `YYYY-MM-DD`, `today`, `tomorrow`, a weekday such as `friday`
  (the next one; today counts), or `+N` for N days from today. The tool uses
  the Mac's local time zone.

### Output

Every command prints exactly one JSON object.

```json
{"ok": true, "changed": "moved to lane running", "task": {"id": "…", "title": "…", "board": "MatFil",
 "boardID": "…", "lane": "running", "dueDate": "2026-11-21", "plannedForToday": false,
 "daysUntilDue": 2, "deadlineStatus": "upcoming"}}
```

```json
{"ok": false, "error": "No board named \"Matfill\"", "hint": "Existing boards: \"Today\", \"MatFil\", …"}
```

A failure exits with status 1 and changes nothing. `lane` is one of `todo`,
`running`, `done`, or `completed` (ticked off). `deadlineStatus` is `overdue`,
`dueToday`, or `upcoming`.

## Concepts, mapped to the app

- **Lanes**: Todo / Running / Done are the columns of a board. They're stored as
  the task's `statusOverride`; no value means Todo.
- **Complete** is the checkmark button. It sets `isCompleted` and
  `completedAt`, and hides the task from the lanes. This is different from the
  Done lane. `lane` on a completed task reopens it first and says so in its
  reply.
- **Today** is a projection. A project task planned for a day keeps its board
  and gets `plannedFor` (date) and `todayOrder` (0 = top priority). Tasks stored
  directly on the Today board are personal captures. `add-task --today`,
  `today-add` and `today-set` create the Today board if it's missing, as the app
  does.
- **Deadlines** are calendar dates (`dueDate`, `YYYY-MM-DD`). Completing a task
  never clears its deadline.

## How it stays safe alongside the app

Each write command:

1. Takes the exclusive advisory lock on `boards.json.lock`. The Mac app and the
   Kindle integration use the same lock, so writers never interleave.
2. Re-reads `boards.json` inside the lock.
3. Changes only the fields it needs. Unknown fields are kept untouched.
4. Writes a temporary file, fsyncs it, and atomically renames it over
   `boards.json`. The app never sees a half-written file.

The app polls the file every 2 seconds. It also checks the file before each of
its own saves, and merges outside changes against its last-known baseline:
- Edits to different fields from both sides survive.
- A task deleted by the CLI stays deleted unless you edited that same task in
  the app at the same moment.
- Read commands don't lock or write.

These properties were verified against the live app. Fifteen parallel
`add-task` calls all survived; lane, deadline, board and Today changes stuck
through the app's own saves; deletions didn't come back.

If the app isn't running, edits simply wait in the file, and the app picks them
up on next launch.

## Testing and development

```bash
python3 -m unittest discover -s Tests/integration -p 'test_*.py'
```

Point the tool at a scratch copy with `TASKBOARD_FILE`, never at real data,
when experimenting:

```bash
cp ~/Library/Application\ Support/taskboard/boards.json /tmp/boards.json
TASKBOARD_FILE=/tmp/boards.json taskboard-cli add-task --board Inbox --title "Try me"
```
