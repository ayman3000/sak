# sak

<p>
  <img src="https://img.shields.io/badge/status-alpha-yellow" alt="Alpha">
  <img src="https://img.shields.io/badge/macOS-15%2B-blue" alt="macOS 15+">
  <img src="https://img.shields.io/badge/Swift-6.2-orange" alt="Swift 6.2">
  <img src="https://img.shields.io/badge/license-MIT-green" alt="MIT">
</p>

**A lightweight coding agent for your terminal, written in Swift.** Reads your code, fixes bugs, runs tests and automates dev tasks with the model you choose — asking before it changes anything. Chat with it, pipe into it, or run it in CI.

Built on [SwiftAgentKit](https://github.com/ayman3000/SwiftAgentKit), the open-source engine behind [Naseem](https://naseemformac.com), the AI agent for Mac — about 5,600 lines on top of it.

> **Want it in a Mac app?** [Naseem](https://naseemformac.com) is the full desktop agent: it works in your projects, files and apps, and has memory and skills. Naseem Pro adds the iOS Simulator, Mac app control, sub-agents and a reviewer. `sak` and Naseem share project notes and skills, so you can switch between the terminal and the app at any time. [See how they work together ↓](#works-with-naseem)

A real session, as recorded (kimi-k2.6:cloud through Ollama; the folder's path shortened). It opens with what the agent has, then asks before each change:

```
╭─ sak 0.3.0-alpha ────────────────────────────────────────────────────────────────────────────────────╮
│ ███████  █████  ██   ██            │ Tools                                                           │
│ ██      ██   ██ ██  ██             │ files  list_dir, search_files, read_file, edit_file,            │
│ ███████ ███████ █████              │        write_file                                               │
│      ██ ██   ██ ██  ██             │ shell  run_shell                                                │
│ ███████ ██   ██ ██   ██            │ web    web_search, fetch_url                                    │
│ a coding agent for your terminal   │                                                                 │
│                                    │                                                                 │
│ model   kimi-k2.6:cloud            │                                                                 │
│ via     Ollama                     │                                                                 │
│ folder  ~/projects/DateKit         │                                                                 │
│ mode    asks before changes        │                                                                 │
│ window  262K tokens                │                                                                 │
│ config  ~/.config/sak/.env         │                                                                 │
│                                                                                                      │
│ 8 tools · 0 skills · /help for commands · Ctrl-C stops a request · Ctrl-D quits                      │
╰──────────────────────────────────────────────────────────────────────────────────────────────────────╯

── kimi-k2.6:cloud · ctx 0/262K ▱▱▱▱▱▱▱▱▱▱ 0% · DateKit · asks before changes ──────────────────────────
❯ the date parser test fails — find out why and fix it

→ list_dir path=.
  ✓ Package.swift ⏎ Sources/ ⏎ Tests/
→ list_dir path=Sources
  ✓ Core/
→ list_dir path=Tests
  ✓ CoreTests/
→ list_dir path=Sources/Core
  ✓ DateParser.swift
→ list_dir path=Tests/CoreTests
  ✓ DateParserTests.swift
→ read_file path=Sources/Core/DateParser.swift
  ✓ import Foundation ⏎  ⏎ /// Parses the timestamps our server sends, e.g. "2025-12-29 14:30". ⏎ public…
→ read_file path=Tests/CoreTests/DateParserTests.swift
  ✓ import XCTest ⏎ @testable import Core ⏎  ⏎ final class DateParserTests: XCTestCase { ⏎     func test…
The bug is in DateParser.swift: the format string uses hh (12-hour clock) but the timestamp uses 14:30, which requires HH (24-hour clock).
? allow edit_file Sources/Core/DateParser.swift  (1 → 1 lines):
    -         formatter.dateFormat = "yyyy-MM-dd hh:mm"
    +         formatter.dateFormat = "yyyy-MM-dd HH:mm"
  [y]es  [n]o  [a]lways for edit_file  [A] everything this session › y
→ edit_file Sources/Core/DateParser.swift  (1 → 1 lines)
  ✓ Replaced 1 occurrence in Sources/Core/DateParser.swift.
? allow run_shell command=swift test 2>&1
  [y]es  [n]o  [a]lways for run_shell  [A] everything this session › y
→ run_shell command=swift test 2>&1
  ✓ exit 0 ⏎ [0/1] Planning build ⏎ Building for debugging... ⏎ [0/3] Write sources ⏎ [1/3] Write swift-…
Fixed. The DateParser used hh:mm (12-hour clock), so 14:30 couldn't be parsed. Changed to HH:mm (24-hour clock). Tests now pass.

── kimi-k2.6:cloud · ctx 1.1K/262K ▰▱▱▱▱▱▱▱▱▱ 0% · DateKit · asks before changes ───────────────────────
❯
```

## What it does

- **Reads and changes code in one folder**: lists, searches and reads files, edits them in place (search-and-replace, never a rewrite you didn't see), writes new ones, runs build and test commands, fetches web pages, and searches the web with a Tavily key. File tools can't leave the folder you started in.
- **Finds its way in big projects and keeps a plan**: `code_map` lists every source file with the functions, types and classes it defines and their lines (Swift, Rust, Python, JS/TS, Go, Kotlin, Java, C#, Dart, Ruby, PHP), so the agent reads only the lines it needs. `todo` keeps a task list you see update as it works; if it says it's done with steps still open, sak sends it back once to finish them or say why not.
- **Sub-agents that do the work**: `delegate` hands work to helper agents with a fresh context; only their answers come back. Read-only helpers research (several questions side by side). A writing helper owns paths (`"writes": ["backend"]`): it can read the whole project but edit only there, and its shell commands run under macOS's `sandbox-exec`, so a write anywhere else in the project fails. Several writers run at the same time, one for `frontend/` and one for `backend/`, and two can't own overlapping paths. Their edits and commands ask like the agent's own, and each prints one line when it finishes: `✓ [backend] done · 1 file changed · ran 1 command · 5 tool calls · backend/prices.py · python3 test_prices.py ✓`. To be sure of helpers, ask for them ("use sub-agents: one for frontend/, one for backend/"). From rak.
- **Long chats**: long work keeps its context the way Naseem's does (SwiftAgentKit's ContextManager): finished tool output is set aside, readable again by id (`artifact_read`), and when a chat nears the model's window its older part becomes one summary, with the task list kept word for word.
- **Agents that talk to each other**: `sak --talk --name A` and `--name B` in two terminals, on different models: they message each other with `send_message` and `wait_message`, and you watch with `sak talk log` (see [below](#agents-that-talk-to-each-other)).
- **Servers in the background**: the agent can start a dev server and keep working; `/jobs` lists and stops them, and a chat that ends with some still running asks first.
- **Asks before anything that changes something** — an edit, a shell command, an MCP tool that acts. Reads never ask. An edit shows the lines it removes (red) and adds (green) before you say yes. One keystroke approves a tool, a whole MCP server, or everything for the session, and `/undo` takes back the files the last request changed.
- **Folder trust**: a cloned repository's own `.sak/mcp.json` (MCP servers are programs sak starts) and sak settings in its `.env` (`SAK_AUTO=1`, `OLLAMA_HOST`, keys) wait until you say you trust that folder — asked once, in a terminal, and remembered in `~/.config/sak/trusted`. Without a terminal they're left out, and sak says so; `--trust` uses them for one run.
- **Works with your MCP servers**: a browser (chrome-devtools), a database, a docs server — from `mcp.json` or, if you use Naseem, the servers you already set up there.
- **Any model you have**: fifteen providers, the same as rak's — Ollama (local or cloud), Anthropic, OpenAI, Gemini, OpenRouter, Hugging Face, Groq, DeepSeek, Mistral, Z.ai (and its GLM Coding Plan), and LM Studio, llama.cpp or vLLM on your Mac; switch mid-conversation and keep the context.
- **Runs unattended**: one request from a script or CI, JSON out, exit codes that mean something; `--read-only` for reviews, `--check-only` for a reviewer that also runs the tests, `--auto` for pipelines you trust.
- **Remembers per folder**: `sak -c` continues the last conversation in this folder; with Naseem it shares project notes and skills.

## Why a terminal agent

- **Where the work already is.** Build output, test failures, git — pipe them straight in: `swift test 2>&1 | sak "why does this fail?"`. No copy-paste into a chat window.
- **Small prompts, fast turns.** sak sends the model a short system prompt, about ten tool schemas and the files it actually read — not a transcript of everything. On the same tasks and the same model, that was a third to a quarter of the tokens of the larger agents and correspondingly faster (see *Measured*).
- **Scriptable.** It composes like any Unix tool: pre-commit hooks, CI steps, a nightly review, or another agent calling it.
- **Readable.** About 5,600 lines of Swift on a public engine: you can see exactly what runs in your folder.

## Use cases

- *Fix this failing test* — the session above: find, read, edit, run the test, report.
- *Review before I commit* — `git diff --cached | sak --read-only "bugs? one paragraph"`.
- *Explain this codebase to me* — `sak -r "how does the sync layer work? files and flow"`.
- *Small, well-defined changes* — add a flag, rename safely, write the missing test, update a README from the code.
- *Front-end checks with a browser* — with chrome-devtools: open the local page, read the console, click through a flow.
- *Batch work in CI* — label issues, lint prose, generate a changelog, each as one `sak --json` call.

Not (yet) a good fit: a multi-day refactor across a large codebase, work that needs a plan you review first, or anything where the tests themselves are the question — see *Status and limits*.

## Install

Requires macOS 15+ and Swift 6.2 (Xcode 26).

```bash
git clone https://github.com/ayman3000/sak.git
cd sak
make install        # builds a release binary and links it to /usr/local/bin/sak
```

If `/usr/local/bin` isn't writable, run `sudo make install`, or install somewhere else with `make install PREFIX=~/.local`. `make install` links to the binary inside the clone, so keep the folder. `make uninstall` removes the link.

`make smoke` runs three real requests (a question, a read-only review of this repo, an edit in a temporary folder) and prints their turns, tool calls and tokens — the quick check after changing sak or SwiftAgentKit.

Then add your keys (only the ones you use):

```bash
mkdir -p ~/.config/sak && cp .env.example ~/.config/sak/.env && open -e ~/.config/sak/.env
```

With no keys set, `sak` uses [Ollama](https://ollama.com) on your Mac. The default model, `kimi-k2.6:cloud`, is an Ollama cloud model, so it needs `ollama signin` first. To stay fully local, pick a model you've pulled, such as `sak -m llama3.2`, or choose one with `/model`.

## Use it

```bash
sak                                   # chat in the current folder
sak "add a --verbose flag to the CLI" # one request, then exit
sak -c                                # continue this folder's last chat
```

| Option | What it does |
|---|---|
| `-P`, `--provider <name>` | use a provider (see *Providers* below); one with no default model needs `-m`, or offers its list in a chat |
| `-m`, `--model <name>` | use a model |
| `-r`, `--read-only` | no edit or shell tools |
| `--talk`, `--name NAME`, `--role TEXT` | join this folder's room of agents (see [Agents that talk to each other](#agents-that-talk-to-each-other)) |
| `--check-only` | a reviewer: read-only, but `run_shell` runs tests and builds in a sandbox that refuses any write to the project; ends with PASS or NEEDS CHANGES |
| `--tools <list>` | only these tools, comma-separated (`read_file,code_map`); `none` for just the model |
| `--no-mcp` | don't start any MCP servers (`mcp.json` or Naseem's) for this run |
| `-C`, `--cwd <dir>` | work in another folder, as if sak were started there |
| `--effort <level>` | reasoning effort for a model that thinks: `none`, `minimal`, `low`, `medium`, `high`, `xhigh`, `max` |
| `--context <n>` | the model's context window in tokens, when sak's guess is wrong |
| `-y`, `--yes`, `--auto` | auto mode: edits, shell commands and MCP tools run without asking (`SAK_AUTO=1` in `.env` does the same for every run) |
| `-c`, `--continue` | continue this folder's last chat |
| `--json` | print one JSON result (for scripts) |
| `-q`, `--quiet` | print only the answer, no progress |
| `--max-turns <n>` | model calls allowed per request (default 30; `0` for no limit); `--turns` is the same |
| `--trust` | use this folder's own `.env` settings and `.sak/mcp.json` for this run without asking |
| `-v`, `-V`, `--version` · `-h`, `--help` | version · help |

### In the chat

Type `/` and a menu of commands opens under the prompt. It narrows as you type:

```
❯ /p
❯ /provider [name] [model]  show or switch the provider (no name: pick from a list)
  /providers                list providers and which ones have a key
  /mcp                      the MCP servers from mcp.json and their tools
  /help                     this list
```

| Key | In the menu |
|---|---|
| ↓ ↑ | move the highlight (it wraps) |
| Enter | run the highlighted command — `/mo` + Enter runs `/model` |
| Tab | put it on the line, ready for its arguments |
| Esc | close the menu and keep what you typed |

| Command | What it does |
|---|---|
| `/model` | show the model and pick another from the provider's list: ↑/↓ move, Enter picks, Esc cancels, typing narrows it (Enter on a name it doesn't list uses that name) |
| `/model claude-opus-5-5` | switch model by name |
| `/provider` | pick a provider from a list that says whether each one's key is set; sak switches to the model you last used there |
| `/provider anthropic` | switch provider by name (see *Providers* below) |
| `/providers` | which providers are ready, and which need a key |
| `/tools` · `/mcp` · `/skills` · `/notes` | what the agent can use and knows |
| `/mic` | speak a request: the words appear as you speak, Enter puts them in the prompt to read and send (Esc drops them); see [Speak a request](#speak-a-request) |
| `/undo` | take back the files the last request changed; again for the request before (see [Safety](#safety)) |
| `/skills off NAME` · `/skills on NAME` | switch a skill off without deleting it, or back on (or just say it: "turn off the trip-plan skill") |
| `/effort` · `/effort high` | how hard a thinking model thinks: pick from a list, or name `none` … `max` (`default`: the model's own); the conversation is kept |
| `/jobs` · `/jobs stop 1` · `/jobs stop all` | servers the agent started in the background: list them, stop one (and what it started) or all |
| `/yes [on\|off]` | auto-approve edits and shell commands; `/yes off` also forgets every "always" answer |
| `/usage` | tokens and tool calls so far |
| `/save` · `/resume` | save and reload conversations |
| `/clear` · `/help` · `/exit` | fresh conversation · this list · quit |

Switching model keeps the conversation, so you can plan with one model and finish with another. Your choice is remembered for next time.

Above each prompt, a line shows the model, how full the context window is (the bar turns yellow at 60% and red at 85%), the folder and branch, and the mode.

With no menu open, ↑/↓ go through your history; Ctrl-R searches it, Ctrl-C stops a running request, Ctrl-D quits. End a line with `\` to keep typing on the next. Text in any language works at the prompt, whatever the terminal's `LANG`.

### Providers

| Provider | Name | Key | Default model |
|---|---|---|---|
| Ollama, on this Mac or its `:cloud` models | `ollama` | none | `kimi-k2.6:cloud` |
| Ollama's cloud, without the Ollama app | `ollama-cloud` | `OLLAMA_API_KEY` | `kimi-k2.6` |
| Anthropic | `anthropic` | `ANTHROPIC_API_KEY` | Claude Sonnet 5 |
| OpenAI · Gemini · OpenRouter | `openai` · `gemini` · `openrouter` | each its own | yes |
| Hugging Face · Groq · DeepSeek · Mistral | `huggingface` · `groq` · `deepseek` · `mistral` | `HF_TOKEN` · `GROQ_API_KEY` · `DEEPSEEK_API_KEY` · `MISTRAL_API_KEY` | pick one |
| Z.ai (GLM), incl. the Coding Plan | `zai` · `zai-coding` | `ZAI_API_KEY` | pick one |
| LM Studio · llama.cpp · vLLM, on this Mac | `lmstudio` · `llamacpp` · `vllm` | none | pick one |

"Pick one": these providers' models change often (or are whatever you loaded), so sak doesn't guess. In a chat it lists them to pick from, and remembers your pick for that provider; a one-off run needs `-m`. The last eight speak OpenAI's API at their own address. Only Ollama, Anthropic, OpenAI, Gemini and OpenRouter have been tried with real requests from sak; the others are set up from their documentation, the same as rak's.

### In scripts and CI

Pipe anything in. Progress goes to stderr, so stdout has only the answer:

```bash
swift test 2>&1 | sak "why does this fail? one paragraph"
git diff --staged | sak "review this diff for bugs" > review.md
```

`--read-only` removes the edit and shell tools — safe to run on any repo. `--json` prints one result object:

```bash
sak --read-only --json "list every TODO with its file and line"
```

`--check-only` is a reviewer that runs the checks too: no edit tools, and `run_shell` runs under macOS's `sandbox-exec`, which refuses any write to the project (an `echo >> file` fails with "Operation not permitted"). Tests and builds still run, since build caches (`.build`, `__pycache__`, …) and the temporary folder stay writable. It can't start background servers, and it ends with a verdict line, **PASS** or **NEEDS CHANGES**. Where the sandbox can't be applied (inside another sandbox) it says so and runs as `--read-only`. From rak.

```bash
sak --check-only -y "Run the tests and review the last commit"
```

```json
{
  "ok": true, "exit_code": 0,
  "provider": "anthropic", "model": "claude-sonnet-5",
  "response": "…", "turns": 4, "tool_calls": 3, "tool_errors": 0,
  "denied_tools": [], "elapsed_seconds": 12.4, "context_window": 200000,
  "usage": { "input_tokens": 18234, "output_tokens": 612, "cached_tokens": 9000 }
}
```

When nobody is there to approve a change, `sak` stops instead of trying something else, and exits with code 3. Pass `-y` (or `--auto`) to allow changes in a pipeline you trust; another agent driving `sak` — Claude Code calling `sak --auto --json "…"`, say — gets one JSON result back and never a prompt.

| Exit code | Meaning |
|---|---|
| 0 | done |
| 1 | error (model or network) |
| 2 | bad usage or missing API key |
| 3 | a tool needed approval and was denied |
| 4 | hit the turn limit (`--turns`) |
| 130 | stopped with Ctrl-C |

### From another agent — Claude Code, Naseem, your own scripts

sak is a command, so any agent that can run commands can use it as a worker: a second opinion, a parallel task in another folder, or a cheap model doing the mechanical part.

```bash
# Claude Code (or anything with a shell) asks sak for a read-only review and gets one JSON object back
sak --read-only --json -q "Review this repository for obvious bugs; list file:line and a sentence each."

# a trusted pipeline: let sak make the change, with the result and exit code to act on
SAK_AUTO=1 sak --json -q "Add a --version flag that prints the version from Package.swift, with a test."
```

Rules that make this safe to automate: `--read-only` has no edit or shell tools at all; without `--auto`/`SAK_AUTO=1` a change that needs approval **stops** (exit 3) instead of trying another way; `--json` always returns one object with `ok`, `exit_code`, `response`, `usage`, and never a prompt; nothing is read from stdin when stdin is idle.

A pre-commit review, for example:

```bash
# .git/hooks/pre-commit
git diff --cached | sak --read-only -q "Reply BLOCK and the reason if this diff has an obvious bug, else OK" | grep -q '^OK'
```

## Settings

`sak` reads `KEY=value` files, like python-dotenv. The first place that has a key wins:

1. the environment (`export ANTHROPIC_API_KEY=…`)
2. `./.env` in the folder you run `sak` in
3. `~/.config/sak/.env`

| Key | For |
|---|---|
| `ANTHROPIC_API_KEY` · `OPENAI_API_KEY` · `GEMINI_API_KEY` · `OPENROUTER_API_KEY` · `OLLAMA_API_KEY` · `HF_TOKEN` · `GROQ_API_KEY` · `DEEPSEEK_API_KEY` · `MISTRAL_API_KEY` · `ZAI_API_KEY` | the cloud providers, each sent only its own key |
| `TAVILY_API_KEY` | turns on the `web_search` tool ([tavily.com](https://tavily.com), free tier) |
| `SAK_PROVIDER` · `SAK_MODEL` | the default provider and model |
| `OLLAMA_HOST` | an Ollama server that isn't `localhost:11434` |
| `SAK_AUTO=1` | auto mode for every run, same as `-y` — for a tool that drives `sak` and can't answer prompts |
| `SAK_ALLOW_HOURS` | how long `sak -c` keeps what you allowed with `a`, `s` or `A` (default 24; 0: always ask again) |
| `SAK_NASEEM=0` | don't read Naseem's notes, skills and MCP servers |
| `SAK_MIC_LANGUAGE` | the language `/mic` listens for (`ar`, `en-US` …; default: the Mac's) |
| `SAK_CONFIG_DIR` | use another folder than `~/.config/sak` (`.env`, `mcp.json`, skills, sessions, set-aside tool output) |

Keys from `.env` files aren't put in the environment, so a shell command the agent runs doesn't inherit them — but a shell command can still read the file, as you could. Keys you `export` in your shell are inherited like any program's environment. Keep keys in `~/.config/sak/.env` rather than a project's `.env`: the agent's file tools reach your project, not your home folder.

## MCP servers

Tools from [MCP](https://modelcontextprotocol.io) servers join the agent's own. Put them in `~/.config/sak/mcp.json` (every project) or `./.sak/mcp.json` (one project, used once you trust the folder), in the same shape Claude Code and Claude Desktop use, so a config can be pasted across:

```json
{ "mcpServers": {
    "chrome-devtools": { "command": "npx", "args": ["-y", "chrome-devtools-mcp@latest", "--isolated"] },
    "docs": { "url": "https://example.com/mcp" } } }
```

If you use Naseem, its enabled MCP servers come along automatically — read from its settings, nothing written back — except servers that need a sign-in (their tokens live in Naseem); `SAK_NASEEM=0` turns that off, and a same-named entry in `mcp.json` wins.

A tool the server marks read-only runs like `read_file`; any other asks first, like an edit (`-y` and `/yes` apply). `--read-only` keeps only the read-only ones. `/mcp` lists the servers and their tools; the banner says how many tools came from where. Every server adds its tool schemas to every request — a browser server is a few thousand tokens per call — so list the ones you use.

### Agents that talk to each other

Several sak sessions in one project folder, each on the model you choose, sending each other messages: one writes the code and another reviews it, or each builds a half. Open one terminal per agent, in the same folder:

```bash
sak --talk --name A -m kimi-k2.6:cloud --role builder
```

```bash
sak --talk --name B -m glm-5.2:cloud --role reviewer --check-only
```

Then give the builder your task ("A test fails in backend/. Fix it."), and press Enter in the reviewer's chat: it starts with its request already typed. Two different models catch more of each other's mistakes than two copies of one, and `--check-only` makes the reviewer one that can't edit.

- **Two roles come with a job.** A `builder` does the work, sends the others what it built and which files to look at (even if nobody has joined yet: a reviewer who joins later reads it), waits for the review, and fixes what comes back until PASS. A `reviewer` (or `checker`) waits, reads the change, runs the tests and answers **PASS** or **NEEDS CHANGES** with the problems, file and line, never editing. A builder that changed files but sent nothing is sent back once to send it, and its last message is refused while a reviewer in the room hasn't said PASS. The role's first word counts (`--role "reviewer: be strict about tests"` is a reviewer), and any other role is a label the others see and the agent is told.

- **Two tools.** `send_message` (`text`, `to` a name or `all`, `last` on the final one) and `wait_message` (`minutes`, default 10, at most 60). A wait returns as soon as there is something unread, everyone else has left, or the time is up, and always says who is in the room.
- **A message is another model's words, not yours.** Each is handed over labelled that way, and every agent still asks you before it edits or runs anything: nothing in a message approves a tool.
- **Watch and join in** from any terminal in the folder: `sak talk log` (the conversation, then each new message), `sak talk who`, `sak talk say "TEXT"` (or `--to A`), `sak talk clear`. `/talk` in a chat shows who is there.
- **Options:** `--talk`, `--name NAME` (up to 20 letters, digits, `-`, `_`; a name in the room is refused), `--role TEXT` (`builder` or `reviewer` gives the job above), `--talk-limit N` (messages this agent may send, default 40). Each of them turns talk mode on.
- **How it works:** the room is `.sak/talk` in the project (git-ignored): one file per message, numbered by sak so two agents can't take one number, a heartbeat file per agent (one silent for 20 seconds has gone), and `talk.md`, the conversation as text. The file tools can't reach it. A session that finds the room empty starts a new conversation and archives the old one; `sak -c --talk` goes on with it. In a room the turn limit is lifted (one request spans the conversation) and Naseem's journal isn't written, since several agents would each rewrite it. A one-off run that ends without its last message sends its final answer as that message.
- **Agents share the folder:** nothing stops two of them editing the same file. Give each its own part, or let only one edit. From rak.

### Speak a request

`/mic` in a chat listens until you press Enter, showing the words as you speak, then puts them in the prompt for you to read, change and send; it never runs by itself. Esc drops it.

- **The Mac's own speech recognition**: no recorder to install and no API key. On macOS 26 it runs on the Mac (Apple's SpeechAnalyzer); each language's model is downloaded the first time. Arabic and English both work, and `SAK_MIC_LANGUAGE` picks the language (`ar`, `en-US` …; the default is the Mac's). macOS 15 uses the older recognizer, which needs Dictation on (System Settings › Keyboard).
- **The first time**, macOS asks to let **sak** use speech recognition and the microphone. `/mic` runs as its own small app for that, so the question names sak, not your terminal, and you can turn it off in System Settings › Privacy & Security.
- Over SSH it says the microphone is on the other computer. From rak, which records with ffmpeg and sends the audio to Groq or OpenAI instead.

## Safety

- File tools only reach the folder you started `sak` in (paths are resolved, symlinks included, before the check).
- Shell commands can reach anything your user can — that is why each one asks first, unless you pass `-y` or turn on `/yes`. Edits and MCP tools that change things ask too. At the prompt: `y` once, `a` always for that tool, `s` for every tool of that MCP server, `A` for everything, all for this chat. They're saved with the chat (in `~/.config/sak/allowed`, readable by you only), so `sak -c` and `/resume` don't ask for the same things again: sak says in one line what is still allowed. They last 24 hours from the first one you gave; after that a continued chat says so and asks again. `SAK_ALLOW_HOURS=72` sets another length, `0` makes a continued chat always ask, and `/yes off` forgets them at once. A new chat always starts by asking. From rak.
- **See before you say yes.** `edit_file`, `write_file` and `apply_patch` show the lines they remove (red, `-`) and add (green, `+`) before asking, with two unchanged lines around them, cut at 40 lines; a writing helper's edits too. Control characters in the model's text are shown escaped, never sent to your terminal. From rak.
- **`/undo` takes back a request.** It puts back the files the last request wrote with `write_file` or `edit_file`, as they were before it, and removes the ones it made; `/undo` again goes to the request before (up to 20). A writing helper's edits are part of the request. A file changed since (by you or another program) is left alone and named. What shell commands changed stays, and `/undo` says how many ran (in a git repository, `git status` shows what changed). The model is told what was put back, with your next request. Kept in memory for the chat only; a file over 8 MB isn't kept. From rak.
- `--read-only` has no edit or shell tools at all; `--check-only` adds a shell that can't write the project.

## Works with Naseem

If you use [Naseem](https://naseemformac.com), `sak` shares what it knows:

- **Project notes.** Naseem keeps `naseem/project.md`, `rules.md`, `roadmap.md` and `journal.md` in a project. `sak` follows those rules, sees the open roadmap items, and adds a line to the journal when it changed something (in Naseem's own `[build]` format, marked `sak:`) — so Naseem knows what you did in the terminal, and the other way round. A question answered leaves no entry.
- **The project's gate.** Put a test command under `## Gate` in `naseem/rules.md` (in a fenced block, one command a line), and a request that edited files isn't done until every part of it has run after the last edit: if the model says it's done first, sak sends it back (twice at most) to run it and report the real output.

  ````markdown
  ## Gate
  ```
  swift build
  swift test
  ```
  ````
- **Skills.** Naseem's skills are available in `sak` too. Skills `sak` learns go to `~/.config/sak/skills`; it never changes Naseem's.
- **Switch a skill off.** One you don't want used but don't want to delete: `/skills off NAME` in a chat, `/skills on NAME` to bring it back, or say it in words (the agent's `set_skill` asks first). An off skill keeps its file; the agent can't load it from that moment, and later chats don't list it. `/skills` shows the ones that are off. Naseem's skills can be switched off too: only `sak` stops using them. The names are kept in `~/.config/sak/skills-off`. From rak.
- **MCP servers.** The servers you enabled in Naseem work in `sak` too (see [MCP servers](#mcp-servers)).

A typical day: plan a feature with Naseem, fix a failing test with `sak` in the terminal, then let Naseem pick up from the journal. Neither tool loses track of what the other did.

| | `sak` | Naseem |
|---|---|---|
| Where | the terminal, scripts, CI | a native Mac app |
| Models | Ollama, Anthropic, OpenAI, Gemini, OpenRouter | those and more, with a reviewer and a helper model |
| Code, files, shell, web | ✓ | ✓ |
| Project notes and skills | shared: reads them, journals its work | full memory, lessons, skills |
| Workflows on a schedule, Telegram | — | ✓ |
| iOS Simulator, Mac app control, sub-agents | — | Pro |

For the iOS Simulator, Mac app control, sub-agents and a reviewer in a real Mac app, get **[Naseem Pro](https://naseemformac.com)**.

## Build your own

`sak` is about 5,600 lines of Swift on top of SwiftAgentKit, and it's meant to be read as an example of a real agent. Start at [`Sources/sak/Session.swift`](Sources/sak/Session.swift): it builds the agent, its tools and its approval prompt.

```
            SwiftAgentKit            the agent loop, tools, memory, skills
                 │
        ┌────────┴────────┐
       sak              Naseem       sak: Terminal.swift (prompt, Ctrl-C),
    terminal           Mac app            Welcome.swift, SlashMenu.swift (the panel, the / menu),
        │                 │               Session.swift (agent, tools, approvals),
        └────────┬────────┘              ProjectContext.swift (the shared notes and skills)
                 │
       naseem/ notes · skills        in your project folder and ~/Library/Application Support/Naseem
```

The engine's own examples are in [SwiftAgentKit/Examples](https://github.com/ayman3000/SwiftAgentKit/tree/main/Examples).

## Measured

On an internal benchmark of six coding tasks (Swift, Python, TypeScript, one React app from scratch; hidden tests grade the result), run the same day on the same model:

| | kimi-k2.6:cloud (Ollama Cloud, no prompt caching) | Claude Haiku 5.5 (Anthropic API) |
|---|---|---|
| sak | 10/12 pass · 1,013 s total · 89K tokens in (median) | 6/6 · 274 s · 599K in (total) |
| Claude Code | 10/12 · 2,691 s · 308K in — *different day* | 5/6 · 356 s · 2.27M in |
| Hermes | 12/12 · 4,173 s · 155K in — *different day* | — |

On the three tasks re-run the same day on kimi, sak was 1.2–2× faster than Claude Code and Hermes with a third to a quarter of the tokens; with Anthropic's prompt caching the time gap narrows to about 1.3× and the token gap stays. Small tasks, one person's harness, your mileage will vary — the point is the shape: fewer tokens per call, fewer calls. Both failures were the model editing a protected test or papering over a test environment; the prompt now forbids the first.

## Status and limits

`sak` is **alpha** (0.3.0-alpha). Commands, flags and the `--json` fields may change before 1.0. CI builds it and runs its tests on every change; `make smoke` runs three real requests against a model. Tested day to day with Ollama; Anthropic and OpenAI through the benchmark; Gemini and OpenRouter use the same code with less real-world time.

What it doesn't do yet, honestly:

- **No plan step.** It reads, then acts; there is no plan you approve first. For a big change, ask for the plan as a question (`-r`) before asking for the change.
- **No sandbox for the agent's own shell commands.** They run as you, after you approve them (or always, with `--auto`). File tools are confined to the folder; shell commands are not. Only `--check-only` commands (no writes to the project) and a writing helper's (writes only to its paths) are sandboxed; where `sandbox-exec` can't be applied (inside another sandbox) a writing helper gets no shell at all.
- **A writing helper's sandbox lets build caches through** (`.build`, `__pycache__`, `.pytest_cache`, …) so its tests can run, and a `swift build` in a helper writes the shared `.build`. Running a whole-project build from two writers at once can still collide; have the main agent run the final build.
- **Keys in `.env` are readable** by a shell command you approve, like any file. Keep keys in `~/.config/sak/.env`, not in a project.
- **It can still touch tests you asked it to make pass** — the prompt forbids it, models sometimes do it anyway. Protected tests in a hidden copy are the real guard.
- **One conversation per folder** with `-c`; no branching, no sharing across machines.
- **Tab completes commands, not file names**, and the `/` menu hasn't been tried with Ctrl-Z or while the window is being resized.
- **Tokens, not dollars**: `/usage` shows counts, not cost.
- **MCP servers cost tokens**: every server's tool schemas ride along on every request; a browser server is a few thousand tokens per call. List the ones you use.
- **macOS only**, Swift 6.2 to build; no Homebrew formula yet (coming).

Please [report anything that breaks](https://github.com/ayman3000/sak/issues).

## License

MIT — see [LICENSE](LICENSE).
