# Signed in to a Reiner's Music server with Google: your devices see each other.

account-title = Reiner's Music account
account-desc = Sign in with Google to see your phone and your other computers in Play on, wherever they are.
account-signed-in = Signed in as { $email }. Your other devices show in Play on.
account-finish-in-browser = Finish signing in in your browser.
account-sign-in = Sign in with Google
account-sign-out = Sign out
account-server = Server
account-server-hint = reinersbot.space/music
account-bad-server = That server address doesn't look right. It needs to start with https://.
account-not-a-server = That address isn't a Reiner's Music server.
account-no-google = That server doesn't offer signing in with Google. Link with its code instead.
account-timed-out = Signing in took too long. Try again.
account-browser-done = You're signed in to Reiner's Music. You can close this tab.
account-signed-out = This computer was signed out of your Reiner's Music account.
account-not-sent = Couldn't reach that device. Check that Reiner's Music is open on it.
account-your-devices = Your devices
account-device-closed = Open Reiner's Music on it to play there
account-playing-on = Playing on { $name }
account-nothing-to-send = Play something first, then send it to another device.

# Play on › Discord: Reiner's AI plays in a voice channel.

discord-out-title = Discord
discord-out-desc = Put the key Reiner's AI gave you here, and Play on lists your Discord servers' voice channels. It's forgotten when you close the app.
discord-out-ready = Play on lists your Discord voice channels, until you remove the key or close the app.
discord-out-key = Key from Reiner's AI
discord-out-key-hint = 64 letters and digits, never a bot token
discord-out-key-change = In use. Paste another key to change it
discord-out-use = Use
discord-out-remove = Remove
discord-out-bad-key = Reiner's AI doesn't know that Discord key. Ask for a new one.
discord-out-unreachable = Reiner's AI isn't taking music right now.
discord-out-loading = Looking…
discord-out-people = { $count ->
    [one] { $count } person
   *[other] { $count } people
}
discord-out-no-servers = This key has no voice channel to play in. Join one in Discord and type /music for a new key.
discord-out-lost = Reiner's AI left the voice channel.
discord-out-no-channels = No voice channels Reiner's AI can play in here.

# A playlist or album playing on Discord by itself, apart from this computer.

discord-list-play = Play on Discord
# { $title } is the playlist's or album's name.
discord-list-where = Pick a voice channel for { $title }. Your own music stays on this computer.
discord-key-how = Join a voice channel in a Discord server that has Reiner's AI, and type /music there. Only you see the key it gives you: paste it here.
discord-out-pick = Voice channel…
discord-out-where = Pick a voice channel. Reiner's AI joins it and plays what you play here.
# { $have } of the playlist's { $count } songs have arrived.
discord-list-sending = Sending songs: { $have } of { $count }. Keep the app open.
discord-list-sent = All songs sent. It plays on if you close the app.
discord-list-cut = The connection to Reiner's AI broke. It plays the songs it got.
discord-list-starting = Playing { $title } in { $channel }
discord-list-playing = Playing { $title }
discord-list-loading = Starting…
discord-list-next = Next
discord-list-stop = Stop
discord-list-empty = There are no songs to play in that.
discord-list-wont-play = The songs in that playlist won't play right now.
discord-list-overwrite-title = Replace what's on Discord?
discord-list-overwrite-output = { $title } is playing on Discord. If you overwrite it, Discord plays what you play here instead.
discord-list-overwrite-list = { $title } is playing on Discord. If you overwrite it, { $new } plays instead.
discord-list-overwrite = Overwrite
