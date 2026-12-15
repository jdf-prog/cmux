---
name: cmux-subagents
description: Hand bounded, mechanical work to a cheap or free model instead of spending the main agent's quota. Covers which work to delegate, finding the cheapest tool-capable models in the live OpenRouter catalog, and running one with your own OpenRouter key as a visible cmux session nested under the caller in the sidebar, which reports back by agent message. Use when the user asks to save credits or cost, to use a cheaper model or a subagent, or when a task is mostly polling, reading logs, checking numbers or reformatting output.
---

# Cheap subagents

Keep the main agent's quota for work that needs judgment. Polling, reading logs,
checking numbers and reformatting output go to a cheaper model running as a
separate process. The main agent writes the brief, checks the answer and stays
responsible for it.

## Decide whether to delegate

Delegate when all of these hold:

- The task has a clear edge and a checkable answer, such as a status, a count or a list.
- It needs no decision the user would hold the main agent to.
- Nothing in it is secret or private (see [What never leaves](#what-never-leaves)).
- Writing the brief costs less than doing the work.

Do it yourself when the task is a handful of tool calls, when it needs this
conversation's context, or when a wrong answer would be acted on without a check.

## Pick a model

Both launchers accept these shortcuts in place of the model ID. Check the
live catalog for availability and price before launching.

- `default` selects `deepseek/deepseek-v4.1-flash-1214` for paid code analysis and tool tasks.
- `batch` selects `qwen/qwen4-35b-a3b` for simple repetitive work.
- `free` selects `meta/muse-ember-1.1:free` for free-only tasks.

An explicit model ID takes precedence. Never select Nemotron.

Prices and free tiers change weekly, so this skill keeps no price table. Read
the live catalog; it needs no key:

```bash
python3 scripts/models.py --free            # free models that can call tools
python3 scripts/models.py --max-price 0.2   # input price up to 0.20 USD per million tokens
python3 scripts/models.py --match deepseek
```

The list is sorted by price, not by ability. To choose within it:

- Prefer a model the user has named, or one recorded as working in the user's own notes or skills.
- Free tiers have daily limits and answer 429 when exhausted. Stop on quota errors. Never turn a free task into a paid task without permission.
- A model that has not been tried gets a one-step task first. Many cheap models handle one tool call well and drift on long chains.
- After two runs that wander or loop, move up one tier. Do not keep paying for retries.

## Where the key comes from

`scripts/run.sh` takes the key from `OPENROUTER_API_KEY` and from nowhere else.
Export it in the shell profile, because a visible subagent starts in a new login
shell that does not inherit the caller's environment. The script does not read
[CC Switch](https://github.com/farion1231/cc-switch) or any other app's saved
credentials.

- Do not switch CC Switch's active provider to reach a cheap model. That moves the user's main session to it as well.
- Always name the model. A provider default can be an expensive one.
- With no key set, say so and ask the user to export `OPENROUTER_API_KEY`. Do not look for keys elsewhere.

## Run a subagent the user can see

Inside cmux, start a subagent as its own session. This is the default, because
the user can watch it, open it and stop it:

```bash
scripts/spawn.sh <model-id> "<short title>" "<brief>" --allowedTools "Read" "Bash(tail:*)"
```

- The session is named `sub: <short title>` and opens directly below the caller, in the caller's group when it has one. It does not take focus.
- It carries the `subagent.parent` status entry, so the sidebar indents it under the caller and shows whose subagent it is.
- When the subagent finishes, the script sends its answer to the caller with `cmux agent message`. The answer arrives through the caller's inbox, so the caller keeps working and does not poll.
- The session stays open after it finishes, so the user can read what it did. Close it once its answer has been used.
- Arguments after the brief go to `claude` unchanged. Allow only the tools the task needs. Never pass a flag that skips permission prompts.
- One task per subagent. State the output format in the brief, for example "Answer with three lines: status, count, first error."

To mark a session someone else started as a subagent of another, set the entry
yourself: `cmux set-status subagent.parent "<parent title>" --workspace <child>`.

## Run a headless subagent

Outside cmux, or for a step of a few seconds whose answer is needed inline:

```bash
scripts/run.sh <model-id> "<brief>" --allowedTools "Read" "Bash(tail:*)"
```

This starts `claude -p` on the chosen model and prints its answer. It shows
nothing in the sidebar.

- It runs in an empty temporary directory, so the subagent does not pay to read this project's instructions. Give absolute paths in the brief. Set `CMUX_SUBAGENT_HERE=1` only when the task needs the project's own instructions.
- Claude Code warns that it does not recognize the model and assumes a large context window. That is expected.

## Treat the answer as unverified

- Recheck any number or claim before it reaches the user or drives an action.
- A subagent supplies material. Conclusions and reports come from the main agent.
- Say in the report which parts a subagent produced when that affects how far they can be trusted.

## What never leaves

A subagent on OpenRouter sends its input to OpenRouter and to the model's
provider. Do not delegate:

- Private or regulated data: personal records, patient data, customer data, unpublished research data. Aggregate counts are fine.
- Tokens, passwords, keys and connection material.
- Decisions that spend money or shared resources, such as submitting compute jobs or placing orders.
- Anything irreversible: deleting, overwriting, pushing, publishing, sending messages.

## Cost

Paid models bill the user's OpenRouter account. Keep one task to a few cents,
and tell the user before a batch that could cost more. If free models are enough
for the task, use them.
