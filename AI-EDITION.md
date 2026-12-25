# HeidiSQL AI Edition

*As of 2026-12-24, version 0.3.2 and later.*

This fork of the HeidiSQL Lazarus/FreePascal port adds an AI assistant that helps write and
understand SQL for the database you are connected to. It is developed on top of the upstream
`lazarus` branch and can be installed next to a stock HeidiSQL.

This page covers how the fork differs from stock HeidiSQL.

## Differences from stock HeidiSQL

| Area | AI Edition | Stock HeidiSQL |
|---|---|---|
| Settings folder | `~/.config/heidisql-ai/` (Linux and macOS), `%LOCALAPPDATA%\heidisql-ai\` (Windows) | `~/.config/heidisql/`, `%LOCALAPPDATA%\heidisql\` |
| Window title and About box | "HeidiSQL AI Edition" | "HeidiSQL" |
| Update check | Releases of this fork on GitHub, tagged `ai-v<version>` | heidisql.com |
| Usage statistics | Never sent, option hidden | Optional, sent to heidisql.com |
| Copy as / export to clipboard | Plain text, plus HTML only when the format has some | Text ends in a NUL byte; CSV and similar offer empty HTML |
| Editing SQLite query results | Works without a database selected in the tree | Fails with "no such table: .sqlite_master" |
| Clipboard on Linux GTK2 | Copying works from the start | Copying does nothing until the SQL autocomplete popup has been shown once |

The client name reported to database servers (`program_name` / `application_name`) stays
"HeidiSQL", and translations are shared with the upstream project.

### First start

When the AI Edition starts for the first time and finds a stock HeidiSQL's settings, it offers to
copy them: sessions, preferences, snippets, custom highlighters and query tab backups. Open tabs
stay with the stock HeidiSQL. Paths inside the settings that
pointed to the stock folder are rewritten to the AI Edition's folder. The stock settings are not
changed. The offer appears only once, also when declined. To bring settings over later, use
**File > Export settings** in stock HeidiSQL and **File > Import settings** in the AI Edition.

Portable mode (a `portable.lock` file next to the executable) keeps its settings next to the
executable as before, and is never offered a copy.

## AI providers

**Tools > Preferences > AI providers** lists the AI servers the assistant can use. Each provider
has a base URL (usually ending in `/v1`), a model and an API key source. **Test** connects and
fills the model list. The provider marked with ★ is the default.

| Server | Base URL | API key |
|---|---|---|
| Ollama (local) | `http://localhost:11434/v1` | None |
| LM Studio (local) | `http://localhost:1234/v1` | None |
| OpenRouter | `https://openrouter.ai/api/v1` | Keychain entry |
| OpenAI | `https://api.openai.com/v1` | Keychain entry |

API keys are never stored in HeidiSQL's settings or in `ai-providers.json`. A provider names
where the key is:

- **Keychain entry:** the system keychain. **Store key...** asks for the key and saves it: in the
  Secret Service (GNOME Keyring, KWallet, KeePassXC) on Linux, or the Credential Manager on
  Windows. On macOS, run the Terminal command that **Store key...** copies to the clipboard.
- **Environment variable:** read when a request starts. Programs started from a desktop menu may
  not see variables set in a shell profile.

HTTPS certificates and host names are verified against the system's trusted certificates. For a
server with a self-signed certificate, tick **Accept untrusted HTTPS certificates**, or add its
CA in **Extra CA file**. Providers are saved in `ai-providers.json` in the settings folder;
**File > Export settings** does not include them.

## Enabling the assistant for a session

The assistant is off for every session until you enable it. In the session manager, select a
session and open the **LLM Settings** tab:

- **Enable AI assistant for this session** turns it on for this connection only.
- **Provider** chooses one of the AI providers, or the default one. **Manage...** opens the
  provider settings.
- **Context notes** are sent with every request: write down what the schema does not say, such
  as units, status codes or conventions.

Sent to the provider with each request: table and column names, types, keys, comments,
approximate row counts, the notes, your message with the earlier ones of the conversation, and the
SQL in the query editor (or only the selected part). No table data, but **values written in the
SQL are sent**, for example an e-mail address in a `WHERE` clause. A line above the prompt box
says what is sent along from the editor. For sensitive databases, use a local provider such as
Ollama, so nothing leaves the computer.

**File > Export settings** includes these session settings (also the notes), but not the AI
providers. After importing on another computer, sessions whose provider does not exist there
show "(removed provider)" until you choose one.

## Generating SQL

**Query > AI assistant panel** shows the assistant on the right side of the main window.
**Query > Generate SQL with AI...** (Ctrl+Shift+G, also in the query editor's context menu) opens
it and puts the cursor into its prompt box.

1. Select a database (or one of its tables) in the tree. Without one, Generate SQL stays disabled,
   because the model needs the schema to write correct SQL.
2. Describe the query and press **Send** or Enter (Shift+Enter starts a new line). The answer
   streams into the panel.
3. Every SQL block of every answer has its own buttons: **Insert** puts the SQL at the cursor of the
   query editor, **Replace** replaces the editor's text, **Copy** copies it. Generated SQL is never
   executed; Ctrl+Z undoes Insert and Replace.
4. SQL that changes data (DML) or the structure (DDL) gets a red warning.

### Refining a query

Keep writing to refine the result: "add their address", "only from last month".

- Each message includes the SQL as it is in the query editor at that moment, so your own changes
  are kept. Select a part to work on that part only.
- Editor text longer than half of the provider's **Context size** (Preferences > AI providers), or
  than 100,000 characters, is not sent along. The panel then asks you to select the part your
  message is about.
- The tables of the last questions and answers are sent with their columns again, so a follow-up
  does not need to name them, also in databases with hundreds of tables. A table is also found by a
  part of its name: "address" finds `customer_addresses`.
- When a request is unclear, such as "show the best customers", the assistant asks a short
  question back instead of guessing. How reliably it does so depends on the model.

Right-click a message to copy it, or to see what was sent with it. **Context sent...** shows the
complete last request. Each query tab has its own conversation. **Clear** starts over, closing the
tab forgets it, and conversations are not saved. Only one question runs at a time; **Cancel** stops
it. In long conversations, the oldest messages are no longer sent.

## Explaining, optimizing and fixing queries

The Query menu and the query editor's context menu also offer:

- **Explain query with AI**: a plain-language explanation of the selected SQL, or of the whole
  editor text when nothing is selected.
- **Optimize query with AI**: a faster version of the query with the same result, plus index
  suggestions as `CREATE INDEX` statements.
- **Fix error with AI**: when a query fails, the panel shows the error with a **Fix error**
  button. The failed statement and the server's message are sent, and the answer contains the
  corrected SQL. A later successful query in the same tab removes the offer, a cancelled one
  does not. The fix is asked with the schema of the database the query ran in, so that
  database must still be selected.

They are part of the tab's conversation, so you can ask about the explanation or refine the
corrected query with a normal message.

Text typed into the prompt box before choosing one of these is sent along as a remark, e.g.
"focus on the joins". As with Generate SQL, nothing is executed.

Tables mentioned in the conversation or in the editor's SQL, the table selected in the tree, and
their foreign key neighbours are sent with their columns; other tables only by name, within the
provider's context size. While a query is running, only schema data that is already loaded is
sent.

## Installing

Releases are for Linux, on the [releases page](https://github.com/ggrace519/HeidiSQL-AI-Edition/releases/latest).
Windows and macOS users build from source (see below).

The easiest way is the package for your distribution (GTK2 build, 64-bit x86), included in
releases after 0.1.0. It is named `heidisql-ai` and can be installed next to a stock HeidiSQL
package. The release's install script picks the right one and installs it with apt or dnf:

```sh
curl -fsSL https://github.com/ggrace519/HeidiSQL-AI-Edition/releases/latest/download/install.sh | sh
```

Or download the package yourself and install it, replacing `<version>`:

```sh
sudo apt install ./heidisql-ai_<version>-1_amd64.deb     # Debian, Ubuntu
sudo dnf install ./heidisql-ai-<version>-1.x86_64.rpm    # Fedora
heidisql-ai
```

The package also adds "HeidiSQL AI Edition" to the application menu. Database client libraries
(MariaDB, PostgreSQL, SQLite, FreeTDS, Firebird) are recommended dependencies, which apt and dnf
install by default.

The install script checks the package against the release's `SHA256SUMS` before installing it,
which catches damaged or incomplete downloads. The attestation also proves the file was built by
this repository's CI, which `SHA256SUMS` alone cannot. To check a download yourself (releases
after 0.2.0):

```sh
sha256sum --check --ignore-missing SHA256SUMS                  # the file is intact
gh attestation verify heidisql-ai_<version>-1_amd64.deb -R ggrace519/HeidiSQL-AI-Edition   # built by this repo's CI
```

Archives are available for GTK2, Qt5, Qt6, and Qt6 for ARM64. The archive has no top folder, so
unpack it into its own folder:

```sh
mkdir heidisql-ai && tar xzf heidisql-ai_0.1.0_linux_gtk2.tgz -C heidisql-ai
./heidisql-ai/heidisql
```

The Qt variants need the Qt5Pas or Qt6Pas library of your distribution.

## Building

```sh
make build-gtk2      # or build-qt5, build-qt6
./out/gtk2/heidisql
```

Requires Lazarus 4.8 and FreePascal 3.2.2. To build the `heidisql-ai` packages, run
`make build-gtk2 packages-ai` (needs [nfpm](https://nfpm.goreleaser.com)); they are written to
`dist/`. Do not use `make deb-package` or `make rpm-package`: they come from upstream and build a
package named `heidisql`, which would replace a stock HeidiSQL package.

## Versioning and releases

The AI Edition has its own version (`AIEDITIONVERSION` in `source/const.inc`), independent of
the upstream version shown in the window title. Releases are tagged `ai-v<version>`, for
example `ai-v0.1.0`. A release is prepared by a pull request that the CI opens after changes
reach the `lazarus` branch; merging it and promoting `develop` publishes the release.

See [CHANGELOG-AI.md](CHANGELOG-AI.md) for changes, and [DECISIONS.md](DECISIONS.md) for the
reasoning behind them.
