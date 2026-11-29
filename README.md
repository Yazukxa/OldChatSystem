# OldChatSystem (server)

The server half of OldChat: proximity chat, whispers, inner thoughts, walk-up delivery, chat logs, temporary and saved mutes, and optional `{Name}` introductions.

Games don't keep a copy of this code. At server start they fetch `src/OldChatServer.luau` from this repo and run it with `loadstring`, so a push here updates every game the next time a server starts. The client (chat box, bubbles, chat log UI) stays inside each game.

## Setting up a game

1. **Game Settings → Security → Allow HTTP Requests** on.
2. **ServerScriptService → LoadStringEnabled** on (Properties window).
3. Copy `loader/GitHubLoader.luau` into the game as a ModuleScript.
4. Create the service and attach the system to it. With e2en, `examples/e2en/Service.luau` is a full drop-in for `Systems/OldChat/Service`. With any other framework:

```lua
local GitHubLoader = require(path.to.GitHubLoader)

local loaded, OldChatServer = GitHubLoader.Load({
	Repository = "Yazukxa/OldChatSystem",
	Ref = "main",
	Path = "src/OldChatServer.luau",
})
if not loaded then
	error(OldChatServer)
end

OldChatServer.Attach(MyChatService, {
	GetCharacterName = function(player)
		return player.DisplayName
	end,
})
```

Every place that runs the loader needs **LoadStringEnabled** and **Allow HTTP Requests** ticked; no script can turn them on. Without them `GitHubLoader` gives up straight away, and the e2en example warns `[OldChatService] Running without chat: ...` naming the missing setting, then carries on with chat off so the rest of the game still boots.

`Attach` adds the methods below to the service table you pass in. That table needs a `Client` table holding remote objects with the Knit/e2en shape: signals with `:Fire(player, ...)` and `:Connect(handler)`, and a property with `:Get()`, `:Set()`, `:SetTop()`, `:SetFor()` and `:GetFor()`. The system calls `Start` itself under e2en; anywhere else, call `service:Start()` once your remotes exist.

## Running from the console

To turn OldChat on for a player with nothing installed in the game, tick **Allow HTTP Requests** and **LoadStringEnabled**, then run this in the F9 server console:

```lua
loadstring(game:GetService("HttpService"):GetAsync("https://raw.githubusercontent.com/Yazukxa/OldChatSystem/main/loader/Run.luau"))()("Username")
```

Use `.unload("Username")` in place of `("Username")` to turn it off. Both take several names.

OldChat replaces the general chat for these players. In the Roblox chat bar, they type normally to talk, `/ow message` to whisper or `/oi message` to think. Only players with OldChat on see those messages, and players with it on don't see anyone else's general chat. Roblox's own `/w` and team chat aren't changed. It needs TextChatService, and it follows Roblox's chat permissions for each player and each pair of players.

Clients can't `loadstring`, so the chat bar and chat window are still Roblox's. Players see their own message the way Roblox shows it, and the server draws the other bubbles.

While anyone has OldChat on, this sets `ShouldDeliverCallback` on `RBXGeneral`. If the game already set its own, that one is lost until the game sets it again or the server restarts, including any mutes or proximity rules in it. e2en games rely on theirs, so it's left alone there. In e2en games, and in games without `RBXGeneral`, players keep normal chat and use `/o message` to talk.

## Client contract

The in-game client has to match these remotes:

| Name | Direction | Arguments |
| --- | --- | --- |
| `Enabled` | property | `boolean` |
| `SendChatMessage` | client → server | `body: string, kind: string` |
| `ReceiveChatMessage` | server → client | `senderCharacter: Model, kind: string, body: string` |
| `ReceiveInaudible` | server → client | `senderCharacter: Model` |
| `ReceiveChatLog` | server → client | `username: string, characterName: string, kind: string, body: string` |

The client works out `kind` from the message prefix (`/w `, `/i `, `/t `) and formats bubbles itself. The server only uses `kind` to look up hearing distance. It also sets the player attributes `Muted` and `ChatLogsEnabled`.

`Enabled` is per player. A player can use OldChat when the global value is on, or when `EnabledFor` returned true for them on join. Messages only go to players who have it on. Chat logs still go to anyone with logs enabled, and the client decides whether to show them.

## Options

Everything is optional.

| Option | Default | What it does |
| --- | --- | --- |
| `Filters` | built-in Proximity, Whisper, InnerThought | Table of `{ [kind]: ChatFilter }`, or a Folder of filter ModuleScripts (pass the same folder your client uses so both sides agree) |
| `WhisperKind` | `"Whisper"` | Which filter counts as a whisper |
| `MaxMessageLength` | `200` | Longer messages are dropped |
| `MessageCooldown` | `0.4` | Seconds between messages per player |
| `WalkUpMessageLifetime` | `8` | How long a message can still reach someone who walks into range |
| `WalkUpCheckInterval` | `0.5` | How often walk-ups are checked |
| `FilterText` | Roblox broadcast filter | `(author, text) -> string?` |
| `GetCharacterName` | `player.DisplayName` | Name shown in chat logs |
| `IsMuted` | `Muted` attribute | Saved mute check |
| `SaveMuted` | returns `true` | Persist a mute; return `false` to refuse it |
| `IsForcedWhisper` | `false` | Forces every message from this player down to whisper range |
| `GetWhisperHearingMultiplier` | `1` | Scales whisper range for this listener |
| `EnabledFor` | nobody | `(player) -> boolean`, checked once on join (retried if it errors). True keeps OldChat on for that player even while the global toggle is off, e.g. `player:IsInGroup(id)` |
| `Introductions` | off | `{ ParseName, SanitizeName, Introduce, Cooldown? }` |

## Service methods

`SetEnabled`, `Enable`, `Disable`, `IsEnabled` (the global toggle; `EnabledFor` players stay on through it), `IsEnabledFor(player)`, `SetChatLogsEnabled`, `IsChatLogsEnabled`, `MutePlayer(player, seconds)`, `IsTemporarilyMuted`, `SetPlayerMuted(player, muted)`, `OnMessageDelivered(callback)`, `GetFilter(kind)`, `Start`.

## Updating and pinning

Push to `main` and new servers pick it up. Servers that are already running keep the copy they loaded. GitHub caches raw files for about five minutes, so a push can take that long to show up.

Anyone who can push to this repo can run code on every game server that loads it. For a live game, set `Ref` to a tag or commit SHA and bump it on purpose, rather than following `main`.

## Checks

```bash
luau-lsp analyze --defs=.luau-types/globalTypes.d.luau --flag:LuauSolverV2=false src loader
selene src loader
```
