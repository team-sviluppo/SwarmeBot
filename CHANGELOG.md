# Changelog

Release notes describe user-visible changes since the previous version and must always be written in English.
Before publishing a release, add a section with its exact version number.

## [0.7.9]

### Models

- The Claude model list follows your account again: current models lead, and Claude Mythos appears if your organization is verified for it.
- If your OpenAI account has Daybreak access, the models that support it get their own entry in the picker (for example "GPT-6-Sol · Daybreak Blue"). The plain entry of the same model asks for standard safeguards.
- When OpenAI moves a request to another model, the chat says so.

### Fixes

- Choosing another Codex model now applies to a chat that has already started, instead of only to new ones.

## [0.7.8]

### Channels

- When a bot tags a teammate in a channel (@Kermit, @everyone), the tag now stands out in bold on a light highlight, so you can see at a glance who is being called in. Email addresses and names that only start like a member's are left as they are.

## [0.7.7]

### Chat

- Two round buttons in the bottom corner of a chat jump to its start (↑) and to its latest message (↓). Each shows only when you are scrolled more than half a screen away from that end. Requires macOS 15 or later.

## [0.7.6]

### Fixes

- Reopening a chat lands on its last message again, instead of sometimes stopping short and leaving you to scroll down. Opening a chat also fetches its latest messages from the engine, so anything the live connection missed shows up.
- Creating a webhook for a channel on a server whose engine is older than 0.7.4 now explains that the server's engine needs an update (Settings › Remote servers), instead of showing "botId: Invalid input: expected string, received undefined".

## [0.7.5]

### Sidebar

- Channels created on a remote server now appear in the sidebar, under that server's bots. Click one to open it: the window switches to that server, as it does for its bots. The sidebar search finds them too, and a server's menu has a new "New channel on …" item.

## [0.7.4]

### Automations

- Webhooks can now target a channel, not only a single bot. Each delivery arrives in the channel as a message: the members @mentioned in the webhook's task answer, otherwise the channel's usual responder (everyone, if the channel only answers mentions). Deleting the channel pauses its webhooks.
- A webhook's page now shows how to call it: where it lives (this Mac or a SwarmeBot server), its URL, its API key (hidden until you reveal it) with copy buttons, a sample JSON payload and a ready-to-paste curl request. The key stays visible on the page instead of being shown only once; webhooks created before this version show it after Rotate Key.

### Fixes

- An automation that starts while you are in a chat of its bot no longer takes that chat's place on screen: you stay where you were, and the run writes in its own chat (a new one, or the one chosen with "Output in the same chat"). If you are looking at something else, the screen no longer jumps to the bot.
- A bot answering in a channel, or running an automation, no longer shows "Working", Stop and a typing bubble in its own chat. That chat says where the bot is working ("Alfa is working in #Team"), and a message you send there waits for the turn to end.

## [0.7.3]

### Sidebar

- Arrange the sidebar the way you like. Sections, Unassigned, Channels and each remote server can go anywhere: drag a header onto another one, or use Move Up and Move Down in its menu. The order you had is kept, new sections join the other sections and new servers go at the bottom.
- Reorder the bots inside a section, or inside a server, by dragging one onto another or with Move Up and Move Down in the bot's menu. Pinned bots stay on top, and new bots go at the bottom of their section. Dropping a bot on a bot of another section moves it there, at that place.
- The order is kept on this Mac.

### Fixes

- Keep this Mac's channels in the sidebar while a remote bot's chat is open. Before, the Channels section disappeared until you went back to a bot on this Mac.

## [0.7.2]

### Chat

- Find text in a chat with ⌘F (Edit › Find in Chat). The bar counts every match in the open chat, ignoring case and accents, and starts from the most recent one. Press Return or ⌘G to go to older matches and Shift-Return or ⇧⌘G to come back, and Esc to close it. Every match is highlighted in yellow and the current one in orange. Bot replies are searched as they appear on screen, including code blocks and tables, and long messages open by themselves when the match is in their hidden part.

## [0.7.1]

### Fixes

- Paste screenshots and images copied from Preview or other apps into the message field with ⌘V to attach them. Before, Paste was unavailable when the clipboard held only an image.

## [0.7.0]

### Chat

- Drop files and images anywhere on a chat to attach them. A "Drop to attach" overlay shows where they go, and dropping on the text field no longer types the file's path.
- Attach images dragged from a browser, Preview or Photos. TIFF, HEIC and other image formats are converted automatically, so they also reach bots on remote servers.
- Paste files copied in the Finder to attach them instead of pasting their names.

## [0.6.6]

### Automations

- Keep an automation's results in one conversation with the new **Output in the same chat** option. Each run continues in the latest `[AUTOMAZIONE]` chat for that automation and makes it the bot's current chat; a new one is opened only when none exists.
- Automations without the option, and webhook runs, still open a new chat for every run. The setting moves with a bot transferred to another engine.

## [0.6.5]

### Remote servers

- Check and update installed Codex, Claude Code and omp harnesses automatically when SwarmeBot starts. Wait while bots are working, retry when they finish, and show each server's result in Remote Servers settings.
- Check for updates manually from the server's Actions menu. Keep logins and configuration, preserve newer versions, and verify official Codex and omp downloads before installing them.

### Fixes

- Install the complete Codex runtime on remote Linux and macOS servers so bots can execute commands. Repair incomplete installations even when the CLI still reports its version, and install Linux sandbox prerequisites during server setup.
- Show Codex runtime and configuration warnings in the chat instead of hiding the reason tools are unavailable.

## [0.6.4]

### Skills

- Control all installed Cylon skills from a single **Cylon** switch in the bot's details. One save sets the default for every member while preserving other skills and existing per-chat choices.
- See how many skills are enabled when the group is partially active, and enable the full group or disable all members together.
- Keep disabled Cylon skills off even when a GitHub source assigns them automatically. Individual skill files and slash commands remain available as usual.

## [0.6.3]

### Fixes

- Show a single, localized warning when shared folders are unavailable, with directions to the Sharing settings. Dismissed warnings stay quiet across automatic reconnections until the folders recover; manual refresh still reports current problems.
- Preserve errors from other actions during automatic shared repository synchronization and clear the folder warning after recovery.
- Recognize GitHub skill repositories such as Cylon whose skill folders are directly at the repository root when the default `skills` entry is absent. Keep validation of custom paths, existing folders and symbolic links, and preserve installed skills when an update is invalid.

## [0.6.2]

### Plugins

- Show and enable Cylon only when the engine profile email belongs to the exact `hextra.it` domain. Missing emails, other domains and subdomains keep it hidden and disabled, even when installed.
- Apply profile email changes immediately across connected clients, blocking Cylon APIs and turn hooks for ineligible profiles while preserving plugin settings and the manual on/off choice.

## [0.6.1]

### Fixes

- Restore the ClickUp list ID field in both the new project sheet and the project editor, visible only while Cylon is enabled. The project's Save button also saves this value, preserving existing list IDs.
- Keep the working indicator's elapsed time when switching away from a chat and returning while the same turn is running.
- Keep the changelog and generated GitHub and Sparkle release notes in English.

## [0.6.0]

### Projects

- Projects can contain any number of repositories, each with a custom label.
- New projects start in the current chat's folder with the Default label.
- Renaming or reordering repositories preserves bot and channel assignments and project scripts.
- Configure the ClickUp list in the Cylon plugin settings, visible only while the plugin is enabled. Existing settings are preserved.

### Plugins

- Cylon is distributed as a private plugin and is automatically included in builds when the private plugin repository is available.
- App and engine builds can exclude private plugins with `--no-private-plugins`.

### Updates

- Updates download from the public repository without a GitHub token in the app.
- The update window and GitHub release show the same notes, with a comparison against the previous version.

## [0.5.3]

### Projects

- Projects can contain any number of repositories, each with a custom label.
- New projects start in the current chat's folder with the Default label.
- Bots and channels continue to choose the repository they work in. Renaming a label preserves assignments and scripts.
- Configure the ClickUp list in the Cylon plugin settings, visible only while the plugin is enabled. Existing settings are preserved.

### Updates

- Updates download from the public repository without a GitHub token in the app.
- The update window and GitHub release show the same changelog, with changes since the previous version.
