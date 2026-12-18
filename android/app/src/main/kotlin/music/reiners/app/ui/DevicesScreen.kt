package music.reiners.app.ui

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.background
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.VolumeUp
import androidx.compose.material.icons.rounded.AccountCircle
import androidx.compose.material.icons.rounded.Cast
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.CheckCircle
import androidx.compose.material.icons.rounded.Cloud
import androidx.compose.material.icons.rounded.Computer
import androidx.compose.material.icons.rounded.Dns
import androidx.compose.material.icons.rounded.GraphicEq
import androidx.compose.material.icons.rounded.PlayCircle
import androidx.compose.material.icons.rounded.Smartphone
import androidx.compose.material.icons.rounded.Speaker
import androidx.compose.material.icons.rounded.SpeakerGroup
import androidx.compose.material.icons.rounded.WifiOff
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import music.reiners.app.model.AppModel
import music.reiners.app.model.Output
import music.reiners.link.AccountDevice
import music.reiners.link.Outputs

/** Where the music plays: the one playing lit up, and the one it's moving to with a spinner until it's there. */
@Composable
fun PlayOnSheet(close: () -> Unit) {
    val model = LocalModel.current
    // Closes once the music has got where it was sent.
    var was by remember { mutableStateOf<Output?>(null) }
    LaunchedEffect(model.moving) {
        if (was != null && model.moving == null && model.error == null) close()
        was = model.moving
    }
    Sheet(close) {
        TopBar("Play on", close, close = true)
        Column(Modifier.verticalScroll(rememberScrollState()).padding(16.dp), Arrangement.spacedBy(12.dp)) {
            PlayOn()
            if (model.link == null) LinkWithCode()
            model.otherDevices.forEach { AccountDeviceRow(it) }
            Small("What plays carries on from where it is. In Reiner's Music on your computer, Play on lists this phone too while the app is open.")
        }
    }
}

@Composable
private fun PlayOn() {
    DeviceCard(Output.Phone, "This phone", Icons.Rounded.Smartphone, "Plays on this phone, with or without Wi-Fi")
    if (LocalModel.current.link != null) ComputerCard()
}

/** The linked computer by its name, and under it everything it can play on. */
@Composable
private fun ComputerCard() {
    val model = LocalModel.current
    LaunchedEffect(model.connected) {
        while (model.connected) {
            model.loadOutputs()
            delay(4000)
        }
    }
    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
        DeviceCard(
            Output.Computer, model.computerName, Icons.Rounded.Computer,
            if (model.connected) "Reiner's Music on your computer" else "Not reachable: is Reiner's Music open, on the same network?",
            enabled = model.connected,
        )
        val outputs = model.outputs?.takeIf { model.connected && it.outputs.isNotEmpty() } ?: return@Column
        Column(Modifier.padding(start = 22.dp).card()) {
            outputs.outputs.forEachIndexed { i, out ->
                if (i > 0) HorizontalDivider(Modifier.padding(start = 52.dp))
                val picked = outputs.current == out.id
                val color = if (picked && model.output == Output.Computer) Accent else Color.White
                Row(
                    Modifier.fillMaxWidth().selectable(picked) { model.playOnComputer(out) }.padding(14.dp),
                    Arrangement.spacedBy(14.dp), Alignment.CenterVertically,
                ) {
                    Icon(icon(out), null, tint = color)
                    Text(out.name, Modifier.weight(1f), color, 15.sp, maxLines = 2, overflow = TextOverflow.Ellipsis)
                    if (picked) Icon(Icons.Rounded.Check, null, tint = color)
                }
            }
        }
    }
}

private fun icon(out: Outputs.Output): ImageVector = when (out.kind) {
    "airplay" -> Icons.Rounded.SpeakerGroup
    "chromecast" -> Icons.Rounded.Cast
    "default" -> Icons.AutoMirrored.Rounded.VolumeUp
    else -> Icons.Rounded.Speaker
}

@Composable
private fun DeviceCard(output: Output, name: String, icon: ImageVector, note: String, enabled: Boolean = true) {
    val model = LocalModel.current
    val going = model.moving == output
    val on = model.output == output && model.moving == null
    val lit = on || going
    val shape = RoundedCornerShape(16.dp)
    val status = when {
        going -> if (output == Output.Phone) "Getting the song from your computer…" else "Sending to your computer…"
        on -> if (model.playing) "Playing here" else "Selected"
        output == Output.Phone && model.computerPlaying -> "Tap to bring what your computer plays here"
        else -> note
    }
    Row(
        Modifier.fillMaxWidth().clip(shape).background(if (lit) Accent.copy(alpha = 0.14f) else Color.White.copy(alpha = 0.06f))
            .border(BorderStroke(1.5.dp, if (lit) Accent.copy(alpha = 0.7f) else Color.Transparent), shape)
            .selectable(on, enabled) { model.moveTo(output) }.padding(14.dp).alpha(if (enabled) 1f else 0.55f),
        Arrangement.spacedBy(14.dp), Alignment.CenterVertically,
    ) {
        Round(icon, if (lit) Accent else Raised)
        Column(Modifier.weight(1f)) {
            Text(name, color = if (on) Accent else Color.White, fontSize = 17.sp, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
            Small(status, color = if (lit) Accent else Dim, lines = 2)
        }
        if (going) Spinner() else if (on) Icon(if (model.playing) Icons.Rounded.GraphicEq else Icons.Rounded.CheckCircle, null, tint = Accent)
    }
}

/** The account's other devices: tapped, the music goes on there. */
@Composable
private fun AccountDeviceRow(device: AccountDevice) {
    val model = LocalModel.current
    val now = device.now?.takeIf { !it.title.isNullOrEmpty() }
    val status = when {
        !device.online -> "Open Reiner's Music on it to play there"
        now != null -> (if (now.playing == true) "Playing " else "Paused: ") + listOfNotNull(now.title, now.artist).joinToString(" · ")
        else -> "Ready"
    }
    Row(
        Modifier.fillMaxWidth().alpha(if (device.online) 1f else 0.55f).card(act = { model.playOn(device) }.takeIf { device.online }).padding(14.dp),
        Arrangement.spacedBy(14.dp), Alignment.CenterVertically,
    ) {
        Round(if (device.isPhone) Icons.Rounded.Smartphone else Icons.Rounded.Computer)
        Column(Modifier.weight(1f)) {
            Text(device.name, fontSize = 17.sp, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
            Small(status, color = if (now?.playing == true) Accent else Dim, lines = 2)
        }
        if (device.online) Icon(Icons.Rounded.PlayCircle, null, Modifier.size(28.dp), tint = Accent)
    }
}

/** Signing in with Google to a Reiner's Music server: no code to scan. */
@Composable
fun SignInCard() {
    val model = LocalModel.current
    val host = LocalHost.current
    val scope = rememberCoroutineScope()
    var server by remember { mutableStateOf(AppModel.DEFAULT_SERVER) }
    var editing by remember { mutableStateOf(false) }
    Column(Modifier.fillMaxWidth(), Arrangement.spacedBy(4.dp), Alignment.CenterHorizontally) {
        Button(
            { scope.launch { model.prepareSignIn(server)?.let(host::open) } },
            Modifier.fillMaxWidth(), enabled = !model.signingIn && server.isNotBlank(),
            colors = ButtonDefaults.buttonColors(containerColor = Color.White, contentColor = Color.Black),
        ) {
            if (model.signingIn) Spinner() else Icon(Icons.Rounded.AccountCircle, null)
            Text("Sign in with Google", Modifier.padding(start = 10.dp, top = 8.dp, bottom = 8.dp), fontSize = 16.sp, fontWeight = FontWeight.SemiBold)
        }
        if (editing) {
            Field(server, "Server", icon = Icons.Rounded.Dns) { server = it }
        } else {
            TextButton({ editing = true }) { Small("Server: $server") }
        }
    }
}

@Composable
fun DevicesScreen() {
    val model = LocalModel.current
    var unlinking by remember { mutableStateOf(false) }
    var unlinkingServer by remember { mutableStateOf(false) }
    var signingOut by remember { mutableStateOf(false) }
    Column {
        TopBar("Devices")
        if (!model.linked) return@Column LinkFirst()
        Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(16.dp), Arrangement.spacedBy(12.dp)) {
            Heading("Play on")
            PlayOn()
            model.otherDevices.forEach { AccountDeviceRow(it) }
            if (model.link == null) {
                LinkWithCode(Modifier.padding(top = 8.dp))
            } else {
                Reach(model.connected, "Connected", Icons.Rounded.Computer, model.computerName, "Unlink") { unlinking = true }
            }

            Heading("Account", Modifier.padding(top = 12.dp))
            val account = model.account
            if (account != null) {
                Row(Modifier.fillMaxWidth().card().padding(14.dp), Arrangement.spacedBy(14.dp), Alignment.CenterVertically) {
                    Box(Modifier.size(44.dp).background(Accent, CircleShape), contentAlignment = Alignment.Center) {
                        Text(account.email.take(1).uppercase(), fontSize = 20.sp, fontWeight = FontWeight.Bold)
                    }
                    Column(Modifier.weight(1f)) {
                        Text(account.name?.ifEmpty { null } ?: "Signed in", fontWeight = FontWeight.SemiBold)
                        Small(account.email, lines = 1)
                    }
                    TextButton({ signingOut = true }) { Text("Sign out") }
                }
                Small("Your devices find each other through your server, from anywhere.")
            } else {
                SignInCard()
                Small("Sign in with the same Google account here and in Reiner's Music on your computer: your devices find each other from anywhere, with no code to scan.")
            }

            val server = model.serverLink
            if (server != null && account == null) {
                Heading("Server", Modifier.padding(top = 12.dp))
                Reach(model.serverUp, "Reachable", Icons.Rounded.Cloud, server.hosts.firstOrNull() ?: "Your server", "Unlink") { unlinkingServer = true }
                Small("When your computer is off, search, playlists, downloads and lyrics come from here. Music plays on this phone.")
            }
        }
    }

    if (unlinking) Confirm(
        "Unlink ${model.computerName}?", "Your downloads stay. To link again, scan the code in Reiner's Music.", "Unlink", { unlinking = false },
    ) { model.unlink() }
    if (unlinkingServer) Confirm(
        "Unlink the server?", "Your downloads stay. To link again, you need a new server code.", "Unlink", { unlinkingServer = false },
    ) { model.unlinkServer() }
    if (signingOut) Confirm(
        "Sign out?", "Your downloads stay. Your other devices stop seeing this phone.", "Sign out", { signingOut = false },
    ) { model.signOut() }
}

/** What's linked, whether it answers, and the way to unlink it. */
@Composable
private fun Reach(up: Boolean, yes: String, icon: ImageVector, name: String, undo: String, act: () -> Unit) {
    Row(Modifier.fillMaxWidth().card().padding(14.dp), Arrangement.spacedBy(14.dp), Alignment.CenterVertically) {
        Icon(icon, null)
        Column(Modifier.weight(1f)) {
            Text(name, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
            Row(horizontalArrangement = Arrangement.spacedBy(5.dp), verticalAlignment = Alignment.CenterVertically) {
                val color = if (up) Green else Orange
                Icon(if (up) Icons.Rounded.CheckCircle else Icons.Rounded.WifiOff, null, Modifier.size(14.dp), tint = color)
                Small(if (up) yes else "Not reachable", color = color)
            }
        }
        TextButton(act) { Text(undo) }
    }
}
