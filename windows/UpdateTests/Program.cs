// Adapted from Poor Man's Text, Copyright (C) 2026 Daniel Müller, WTFPL v2.
// https://github.com/DanielMuellerIR/poormans_text/blob/main/LICENSE

using System.Net;
using System.Security.Cryptography;
using System.Text.Json;
using Favenio;

if (args.Length == 0)
{
    await RunOfflineTests();
    Console.WriteLine("OK: signature, manifest, version, architecture, package, release notes, deferral, redirect policy");
    return 0;
}
if (args is ["--verify", var directory, var expectedVersion])
{
    try
    {
        await VerifyRelease(directory, expectedVersion);
        return 0;
    }
    catch (Exception error) when (error is IOException or InvalidDataException or UnauthorizedAccessException)
    {
        Console.Error.WriteLine(error.Message);
        return 1;
    }
}
Console.Error.WriteLine("Usage: dotnet run --project windows/UpdateTests -- [--verify DIRECTORY VERSION]");
return 2;

static void Require(bool valid, string test)
{
    if (!valid)
        throw new Exception($"Unexpected result: {test}");
}

static void Reject(Action action, string test)
{
    try { action(); }
    catch (InvalidDataException) { return; }
    throw new Exception($"Invalid update accepted: {test}");
}

static async Task RejectAsync(Func<Task> action, string test)
{
    try { await action(); }
    catch (InvalidDataException) { return; }
    throw new Exception($"Invalid update accepted: {test}");
}

static async Task RunOfflineTests()
{
    using var key = ECDsa.Create(ECCurve.NamedCurves.nistP256);
    using var otherKey = ECDsa.Create(ECCurve.NamedCurves.nistP256);
    using var otherCurve = ECDsa.Create(ECCurve.NamedCurves.nistP384);
    string pinned = Convert.ToBase64String(key.ExportSubjectPublicKeyInfo());
    byte[] x64Bytes = "Setup-Test für x64"u8.ToArray();
    byte[] arm64Bytes = "Setup-Test arm64"u8.ToArray();

    object Package(byte[] bytes) => new { size = bytes.Length, sha256 = Convert.ToHexString(SHA256.HashData(bytes)) };
    byte[] Sign(byte[] payload, bool tamper = false)
    {
        var signature = key.SignData(payload, HashAlgorithmName.SHA256,
            DSASignatureFormat.IeeeP1363FixedFieldConcatenation);
        if (tamper) payload[10] ^= 1;
        return JsonSerializer.SerializeToUtf8Bytes(new { payload, signature });
    }
    byte[] Signed(string version = "1.2.10", string schema = "org.favenio.windows.1", object? arm64 = null,
        bool tamper = false) => Sign(JsonSerializer.SerializeToUtf8Bytes(new
        {
            schema,
            version,
            x64 = Package(x64Bytes),
            arm64 = arm64 ?? Package(arm64Bytes)
        }), tamper);

    WindowsUpdate? Check(byte[] bytes, string architecture = "x64") =>
        WindowsUpdate.Verify(bytes, "1.2.9", architecture, pinned);

    var data = Signed();
    var x64Offer = Check(data) ?? throw new Exception("Missing x64 offer.");
    var arm64Offer = Check(data, "arm64") ?? throw new Exception("Missing arm64 offer.");
    Require(x64Offer.FileName == "Favenio-1.2.10-windows-x64-Setup.exe", "x64 release name");
    Require(arm64Offer.FileName == "Favenio-1.2.10-windows-arm64-Setup.exe", "Arm64 release name");
    Require(x64Offer.ReleaseNotesUrl.AbsoluteUri == "https://github.com/DanielMuellerIR/favenio/releases/tag/v1.2.10" &&
        x64Offer.ReleaseNotesUrl == arm64Offer.ReleaseNotesUrl, "release notes for the verified version regardless of architecture");
    Reject(() => _ = (x64Offer with { Version = "1.2.10/../../bad" }).ReleaseNotesUrl,
        "unsafe release notes version");
    CheckDeferral(x64Offer, Check(Signed("1.3.0"))!);
    Require(Check(Signed("1.2.9")) == null && Check(Signed("1.2.8")) == null, "current and older versions");
    Require(Check(Signed("1.3.0"))?.Version == "1.3.0", "version comparison by components");
    foreach (var bad in new[] { "1.2", "1.2.10/..", "1.2.010", "1.2.10.1", "1.2.10-beta", " 1.2.10", "1.2.2147483648" })
        Reject(() => Check(Signed(bad)), $"version {bad}");
    Reject(() => WindowsUpdate.Verify(data, "1.2", "x64", pinned), "invalid installed version");

    Reject(() => Check(Signed(tamper: true)), "modified payload");
    Reject(() => Check(Signed(schema: "org.poormans-text.windows.1")), "manifest for a different product");
    Reject(() => Check("{}"u8.ToArray()), "missing signature");
    Reject(() => Check("{"u8.ToArray()), "malformed JSON");
    Reject(() => Check(Sign("{"u8.ToArray())), "malformed signed JSON");
    Reject(() => Check(new byte[WindowsUpdate.ManifestLimit + 1]), "oversized manifest");
    Reject(() => Check(data, "x86"), "unsupported architecture");
    Reject(() => WindowsUpdate.Verify(data, "1.2.9", "x64", "invalid key"), "malformed public key");
    Reject(() => WindowsUpdate.Verify(data, "1.2.9", "x64", Convert.ToBase64String(
        otherKey.ExportSubjectPublicKeyInfo())), "untrusted P-256 key");
    Reject(() => WindowsUpdate.Verify(data, "1.2.9", "x64", Convert.ToBase64String(
        otherCurve.ExportSubjectPublicKeyInfo())), "wrong elliptic curve");

    foreach (var badPackage in new object[]
    {
        new { size = 0, sha256 = new string('a', 64) },
        new { size = 1073741825L, sha256 = new string('a', 64) },
        new { size = 1, sha256 = new string('a', 63) },
        new { size = 1, sha256 = new string('z', 64) },
        new { size = 1 },
        new object()
    })
        Reject(() => Check(Signed(arm64: badPackage)), "invalid package for the other architecture");
    Reject(() => Check(Sign(JsonSerializer.SerializeToUtf8Bytes(new
    {
        schema = "org.favenio.windows.1",
        version = "1.2.10",
        x64 = Package(x64Bytes)
    }))), "missing architecture");

    using var x64File = new MemoryStream(x64Bytes);
    using var arm64File = new MemoryStream(arm64Bytes);
    await x64Offer.VerifyFileAsync(x64File, default);
    await arm64Offer.VerifyFileAsync(arm64File, default);
    await RejectAsync(() => arm64Offer.VerifyFileAsync(x64File, default), "setup for the wrong architecture");
    x64Bytes[0] ^= 1;
    await RejectAsync(() => x64Offer.VerifyFileAsync(x64File, default), "tampered setup with matching size");
    using var empty = new MemoryStream();
    await RejectAsync(() => x64Offer.VerifyFileAsync(empty, default), "truncated setup");

    foreach (var url in new[]
    {
        "https://github.com.evil.example", "https://github.com:88", "http://github.com",
        "https://x@github.com", "https://github.com/file#fragment", "https://api.github.com",
        "//github.com/file"
    })
        Require(!WindowsUpdate.Allowed(new Uri(url, UriKind.RelativeOrAbsolute)), $"reject {url}");
    foreach (var url in new[]
    {
        "https://github.com/DanielMuellerIR/favenio/releases/download/windows-stable/windows-update.json",
        "https://release-assets.githubusercontent.com/path?token=example",
        "https://objects.githubusercontent.com/path"
    })
        Require(WindowsUpdate.Allowed(new Uri(url)), $"allow {url}");
    await CheckDownloads();
}

static void CheckDeferral(WindowsUpdate offered, WindowsUpdate newer)
{
    var now = new DateTime(2026, 12, 26, 12, 0, 0, DateTimeKind.Utc);
    Require(!offered.IsDeferred(null, false, now), "automatic offer with no stored preference");
    Require(offered.IsDeferred(offered.SkipPreference, false, now.AddYears(1)), "skip persists for the same version");
    Require(!newer.IsDeferred(offered.SkipPreference, false, now), "skip permits a newer version");
    Require(!offered.IsDeferred(offered.SkipPreference, true, now), "manual check overrides skip");

    string reminder = offered.RemindPreference(now);
    Require(offered.IsDeferred(reminder, false, now.AddDays(1).AddTicks(-1)), "later suppresses automatic offers for 24 hours");
    Require(!offered.IsDeferred(reminder, false, now.AddDays(1)), "offer returns at the reminder deadline");
    Require(!newer.IsDeferred(reminder, false, now), "later permits a newer version");
    Require(!offered.IsDeferred(reminder, true, now), "manual check overrides later");
    Require(!offered.IsDeferred(offered.Version + " invalid", false, now), "malformed reminder is ignored");
    Require(!offered.IsDeferred(reminder, false, now.AddDays(-2)), "future reminder after a clock rollback is ignored");
}

static async Task CheckDownloads()
{
    var origin = new Uri("https://github.com/DanielMuellerIR/favenio/releases/download/windows-stable/windows-update.json");
    var asset = new Uri("https://release-assets.githubusercontent.com/asset");
    var payload = "package"u8.ToArray();
    HttpResponseMessage Redirect(Uri location) => new(HttpStatusCode.Found) { Headers = { Location = location } };

    var valid = new DownloadHandler(url => url == origin
        ? Redirect(asset)
        : new HttpResponseMessage(HttpStatusCode.OK) { Content = new ByteArrayContent(payload) });
    using var validClient = new HttpClient(valid);
    using var output = new MemoryStream();
    await WindowsUpdate.FetchAsync(validClient, origin, output, payload.Length, true, default);
    Require(valid.Requests.SequenceEqual(new[] { origin, asset }) && output.ToArray().SequenceEqual(payload),
        "trusted redirect and exact package bytes");

    var large = new byte[200000];
    using var client = new HttpClient(new DownloadHandler(_ => new(HttpStatusCode.OK) {
        Content = new ByteArrayContent(large)
    }));
    using var stop = new CancellationTokenSource();
    using var partial = new MemoryStream();
    try
    {
        await WindowsUpdate.FetchAsync(client, origin, partial, large.Length, true, stop.Token, new StopDownload(stop));
        throw new InvalidDataException("Download ignored cancellation");
    }
    catch (OperationCanceledException) when (stop.IsCancellationRequested) { }
    Require(partial.Length > 0 && partial.Length < large.Length, "cancel after progress");
    using var retry = new MemoryStream();
    await WindowsUpdate.FetchAsync(client, origin, retry, large.Length, true, default);
    Require(retry.ToArray().SequenceEqual(large), "new download after cancellation");

    foreach (var destination in new[] { "https://example.com/asset", "http://github.com/download" })
    {
        var blocked = new DownloadHandler(_ => Redirect(new Uri(destination)));
        using var blockedClient = new HttpClient(blocked);
        await RejectAsync(() => WindowsUpdate.FetchAsync(blockedClient, origin, output, 1024, false, default),
            "redirect to an untrusted destination");
        Require(blocked.Requests.SequenceEqual(new[] { origin }), "untrusted destination never requested");
    }

    var loop = new DownloadHandler(_ => Redirect(new Uri("/loop", UriKind.Relative)));
    using var loopClient = new HttpClient(loop);
    await RejectAsync(() => WindowsUpdate.FetchAsync(loopClient, origin, output, 1024, false, default), "redirect loop");
    Require(loop.Requests.Count == 6, "limit on requests after repeated redirects");

    foreach (int reportedLength in new[] { payload.Length - 1, payload.Length + 1 })
    {
        var wrongLength = new DownloadHandler(_ => new(HttpStatusCode.OK)
        {
            Content = new ByteArrayContent(payload) { Headers = { ContentLength = reportedLength } }
        });
        using var wrongLengthClient = new HttpClient(wrongLength);
        await RejectAsync(() => WindowsUpdate.FetchAsync(wrongLengthClient, origin, output, reportedLength, true, default),
            "body length differs from signed size and advertised length");
    }
}

static async Task VerifyRelease(string directory, string expectedVersion)
{
    _ = WindowsUpdate.ParseVersion(expectedVersion);
    using var envelopeFile = File.OpenRead(Path.Combine(directory, "windows-update.json"));
    if (envelopeFile.Length > WindowsUpdate.ManifestLimit)
        throw new InvalidDataException("Update information exceeds its size limit.");
    var data = new byte[(int)envelopeFile.Length];
    envelopeFile.ReadExactly(data);
    foreach (string architecture in new[] { "x64", "arm64" })
    {
        var update = WindowsUpdate.Verify(data, "0.0.0", architecture, WindowsUpdate.PublicKey);
        if (update?.Version != expectedVersion)
            throw new InvalidDataException($"No signed update for version {expectedVersion}.");
        using var package = File.OpenRead(Path.Combine(directory, update.FileName));
        await update.VerifyFileAsync(package, default);
        Console.WriteLine($"OK: {update.FileName}");
    }
}

sealed class StopDownload(CancellationTokenSource stop) : IProgress<int>
{
    public void Report(int value) => stop.Cancel();
}

sealed class DownloadHandler(Func<Uri, HttpResponseMessage> respond) : HttpMessageHandler
{
    internal List<Uri> Requests { get; } = [];

    protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken)
    {
        var url = request.RequestUri ?? throw new InvalidOperationException("Request has no URL.");
        Requests.Add(url);
        return Task.FromResult(respond(url));
    }
}
