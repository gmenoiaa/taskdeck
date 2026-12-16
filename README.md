# TaskDeck

A native macOS app (SwiftUI) to manage the tasks I work on across several trackers.

- Kanban board with configurable columns
- Per-task timers, with a menu bar item showing what is running
- Redmine, Jira and GitHub: ticket details, comments, status and assignee, "Assigned to me" import
- Redmine: log tracked time to the issue
- Private notes per task
- Review requests from every GitHub account signed in to `gh`: a notification for each new one, with a button to start a review session
- New comments on the tickets of your tasks: a notification for each, which can also ask the task's agent session to read it
- Inbox window: every notification, every pull request of your tasks and your open ones on GitHub (reviews, checks, conflicts), and the tickets assigned to you
- Goals: group tasks from any space with the notes, links, mails and files that go with them; import a Jira epic, Redmine parent issue or GitHub milestone as a goal; ask Claude where a goal stands
- "Explain" a ticket in simple words with the Claude API
- Daily standup per space: Claude writes the Yesterday / Today / Blockers update from the space's tasks, by itself when the reminder is due, to copy into the team chat

## Build

Requires Xcode (Swift 5.9+) on macOS 14 or later.

```bash
./build.sh --install --open
```

This builds a release binary, bundles `TaskDeck.app`, signs it and installs it in `/Applications`.
`./scripts/make-icon.sh` regenerates the app icon.

## Data

Tasks and settings live in `~/Library/Application Support/TaskDeck/data.json`.
API keys and tokens are stored in the macOS Keychain, never in that file or in this repository.
