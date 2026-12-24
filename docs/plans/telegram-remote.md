# Plan: remote control over Telegram

## What it does

The Telegram bot already takes a reply to a session's notification, a notification's buttons and
`/waiting`. This adds enough to carry on with the work away from the Mac: see the board, open a
task, write to any of its sessions that takes a message, and (one level up) start, stop and move
work.

Off by default, per Mac, with three levels (**Settings, Notifications, Telegram, Remote
control**):

| Level | What the chat may do |
| --- | --- |
| Off | As before: a notification's reply and buttons, `/waiting` |
| Read and reply | `/tasks`, `/task`, `/sessions`, `/status`, a task's card, a session's whole last answer, and a reply to a session's message |
| Read, reply, start and stop work | Also Queue for Agents, Choose Repository, Stop Session and Move |

## Commands and buttons

- `/tasks [words]`: tasks by column, in progress first and not-started last, done only when
  words are given. Words narrow it by reference, title, space or column. Twenty at most, each
  with a button that opens its card.
- `/task <reference or words>`: one task's card, or the list when several match.
- `/sessions`: this Mac's sessions, the ones waiting for you first. Sessions of other Macs are
  counted, not listed: each Mac's bot answers for its own.
- `/status`: the Mac, the level, sessions, the agent queue, what waits, and whether the Mac is
  kept awake.
- A card is the task (reference, title, space, column, link, pull requests, the queue's note)
  and then one message per session on this Mac. A reply to a session's message goes to that
  session through `AppStore.reply`, with the rules a notification's reply already has.
- Buttons on a card or a session's message: Full Answer, Queue for Agents, Choose Repository…,
  Move…, Stop Session.

## Rules

- **A fixed list.** Commands are cases of `TelegramInbox.Command`, buttons are
  `TelegramOffer.Kind`. Text typed in the chat only ever reaches a session, as its next message.
  Nothing from Telegram runs a command, merges, writes to a tracker or to GitHub, answers a
  permission or a question with choices, or changes a setting.
- **A button names nothing.** Its data is an index into what that message offered
  (`telegramSent`), so a press cannot ask for something the Mac did not offer.
- **Changes are confirmed and fresh.** Queue and Stop send a second message with the button that
  does it; Move's column and the repository are that second step already. The button that makes
  the change works once, within 15 minutes of its message, and the state is checked again when
  it is pressed. Buttons that only read can be pressed again.
- **What goes out.** A task is written from `BoardTask`, the shape the operator gets: no notes,
  reminders, tracked time, paths or Claude homes. A session's whole last answer goes only when
  asked for.
- **A record.** Every message sent to a session and every change made from Telegram is kept in
  the notice history ("From Telegram") and shows in the Inbox.
- **Moves are quiet.** A move from Telegram is `operatorMove`: no status question, nothing sent
  to the tracker, no timer started. The agents' column is entered only through Queue for Agents,
  which takes a not-started task with no session working on it.
- Still only the connected user, in the connected chat.

## Limits

- The Mac must be awake with TaskDeck open. `/status` says whether it is being kept awake.
- A session on another Mac is answered by that Mac's bot.
- Codex and Claude app sessions take no messages; only Claude Code sessions can be stopped.
- A session stopped on a question with choices, a plan or a permission is still answered on the
  Mac only.

## Later

- Answering `AskUserQuestion` choices and plan approvals with buttons. Needs a test per runner:
  Orca types into a terminal, Claude Code stops and resumes the session.
- Holding a message for a session that is working until its turn ends.
- `/op <text>` to the operator (`tellOperator`), a new task from text, timers.
- Choosing which spaces Telegram sees. For now all of them, as notifications already send their
  titles.
