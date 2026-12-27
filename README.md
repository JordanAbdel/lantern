<img src="docs/icon.png" width="96" alt="">

# Lantern

A native Mac app for finding things, keeping track of work, and reading. Everything it keeps is plain Markdown in your own Obsidian vault.

![An issue board in Lantern](docs/board.png)

- **Launcher:** press Option+Space to find apps, files, notes and issues, add a task, do sums, convert money and units, or paste from clipboard history.
- **Tasks:** issues, projects, cycles, boards, filters and saved views, all driven from the keyboard.
- **Reading:** save a web page as clean text, highlight it, add notes, turn a highlight into an issue, and see your highlights again in a short daily review.
- **Today:** what's due, in progress or stalled, with a daily note.

![An article with highlights](docs/reading.png)

There's no account, server or tracking. Lantern goes online only to fetch pages you save and the European Central Bank's daily exchange rates.

## Before you use it

This is an early version, built for one person's Mac. Try it on a copy of your vault first.

- It writes only inside a folder called `Hub/` in the vault, and never deletes a note. "Delete" moves it to `Hub/Archive/`.
- It refuses to use a vault that's in iCloud Drive.
- "Hub" was the project's first name. It's still used in the code, the vault folder and issue IDs such as `HUB-12`.

## Install

You need an Apple silicon Mac with macOS 26, Xcode 27 and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

1. Tell Lantern where your vault is:

   ```sh
   mkdir -p ~/Library/Application\ Support/Hub
   echo "~/Notes/MyVault" > ~/Library/Application\ Support/Hub/vault.txt
   ```

2. Build it and put it in Applications:

   ```sh
   Scripts/install.sh
   ```

3. Open Lantern. The launcher starts with it and stays in the menu bar.

Without a signing certificate, macOS may ask for permissions again after each build. To use yours, create `Apps/signing.local`:

```sh
LANTERN_SIGN="Apple Development"
LANTERN_TEAM=YOURTEAMID
```

Pasting for you and moving windows need Accessibility permission. The launcher's Settings has the steps.

## Working on it

| Folder | What's in it |
|---|---|
| `Sources/HubCore` | Markdown, index, search, everything shared |
| `Sources/hubd` | The background helper. It does all the writing |
| `Sources/HubCLI` | The `hub` command |
| `Apps` | The window, and the launcher that lives inside it |
| `Acceptance` | Engine tests |

Some tests need the generated vault. Make it once with `Scripts/make_test_vault.py`, then run `Scripts/build.sh`. The search accuracy test, `searchFindsTheRightThing`, reads a private list of file names that isn't in this repo, so it fails here.

`Scripts/hub-test.sh OUTDIR` drives the real window with key presses on a throwaway copy of that vault.

## Credits

Lantern uses [GRDB](https://github.com/groue/GRDB.swift). The way tasks work is inspired by Linear, with original code and artwork. It isn't connected to Linear, Obsidian, or any other app called Lantern.

[MIT licence](LICENSE)
