using System.IO;
using System.Net.Sockets;
using System.Text;
using System.Text.Json;

internal static class LoopbackChat
{
    // Answer one synthetic chat-completion request and return its JSON for the caller's assertions.
    public static Task<JsonElement> RespondAsync(TcpListener listener, string contentJson) => RespondAsync(listener, _ => contentJson);

    // Same, with the answer chosen from the request, for concurrent requests that arrive in either order.
    public static async Task<JsonElement> RespondAsync(TcpListener listener, Func<JsonElement, string> contentJson)
    {
        using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(15));
        var token = timeout.Token;
        using var client = await listener.AcceptTcpClientAsync(token);
        using var stream = client.GetStream();
        string header = await ReadHeaderAsync(stream, token);
        string length = header.Split("\r\n").Single(line => line.StartsWith("Content-Length:", StringComparison.OrdinalIgnoreCase));
        var body = new byte[int.Parse(length.Split(':')[1])];
        await stream.ReadExactlyAsync(body, token);
        using var request = JsonDocument.Parse(body);
        await WriteJsonAsync(stream, "{\"choices\":[{\"message\":{\"content\":" + contentJson(request.RootElement) + "}}]}", token);
        return request.RootElement.Clone();
    }

    // Answer one bodiless request (such as GET /v1/models) with the given JSON and return the request head.
    public static async Task<string> RespondGetAsync(TcpListener listener, string responseJson)
    {
        using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(15));
        var token = timeout.Token;
        using var client = await listener.AcceptTcpClientAsync(token);
        using var stream = client.GetStream();
        string header = await ReadHeaderAsync(stream, token);
        await WriteJsonAsync(stream, responseJson, token);
        return header;
    }

    static async Task<string> ReadHeaderAsync(Stream stream, CancellationToken token)
    {
        var header = new List<byte>();
        var one = new byte[1];
        while (header.Count < 65536) {
            await stream.ReadExactlyAsync(one, token);
            header.Add(one[0]);
            if (header.Count >= 4 && header[^4] == '\r' && header[^3] == '\n' && header[^2] == '\r' && header[^1] == '\n') break;
        }
        return Encoding.ASCII.GetString(header.ToArray());
    }

    static async Task WriteJsonAsync(Stream stream, string json, CancellationToken token)
    {
        var response = Encoding.UTF8.GetBytes(json);
        await stream.WriteAsync(Encoding.ASCII.GetBytes($"HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {response.Length}\r\nConnection: close\r\n\r\n"), token);
        await stream.WriteAsync(response, token);
    }
}
