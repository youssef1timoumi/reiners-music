// Passes bytes between the installer's Linux and Apple's iPhone driver on this computer
// (127.0.0.1:27015). It connects nowhere else.
using System;
using System.IO;
using System.Net.Sockets;
using System.Threading;

static class Relay
{
    static void Pass(Stream from, Stream to)
    {
        var bytes = new byte[65536];
        try
        {
            int n;
            while ((n = from.Read(bytes, 0, bytes.Length)) > 0) { to.Write(bytes, 0, n); to.Flush(); }
        }
        catch (IOException) { }
        catch (ObjectDisposedException) { }
    }

    static int Main()
    {
        var driver = new TcpClient();
        try { driver.Connect("127.0.0.1", 27015); } catch (SocketException) { return 1; }
        driver.NoDelay = true;
        var net = driver.GetStream();
        // Either side gone, it's over.
        var over = new ManualResetEvent(false);
        ThreadStart up = () => { Pass(Console.OpenStandardInput(), net); over.Set(); };
        ThreadStart down = () => { Pass(net, Console.OpenStandardOutput()); over.Set(); };
        new Thread(up) { IsBackground = true }.Start();
        new Thread(down) { IsBackground = true }.Start();
        over.WaitOne();
        return 0;
    }
}
