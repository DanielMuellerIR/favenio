// Adapted from Poor Man's Text, Copyright (C) 2026 Daniel Müller, WTFPL v2.
// https://github.com/DanielMuellerIR/poormans_text/blob/main/LICENSE

using System.IO;
using System.Net;
using System.Net.Http;
using System.Security.Cryptography;
using System.Text.Json;

namespace Favenio;

internal sealed record UpdatePackage(long Size, string Sha256);

internal sealed record WindowsUpdate(string Version, string Architecture, UpdatePackage Package)
{
    internal const string PublicKey = "MFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAE0VvaFqvxbJ7XwO5RFEg0LSW7dI/19q44etVDgDkOY41PpT1qVCvot2FXH1YpDVHqtftj9MWRWvfzc/e6NAFG+Q==";
    internal const int ManifestLimit = 64 * 1024;
    private const long PackageLimit = 1024L * 1024 * 1024;
    private const string Releases = "https://github.com/DanielMuellerIR/favenio/releases/";
    private const string ManifestAddress = Releases + "download/windows-stable/windows-update.json";
    private const string Schema = "org.favenio.windows.1";
    private const string P256Oid = "1.2.840.10045.3.1.7";

    private sealed record Envelope(byte[]? Payload, byte[]? Signature);
    private sealed record Manifest(string? Schema, string? Version, UpdatePackage? X64, UpdatePackage? Arm64);

    private static readonly JsonSerializerOptions Json = new()
    {
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase
    };

    private static readonly HttpClient Client = new(new HttpClientHandler
    {
        AllowAutoRedirect = false,
        UseCookies = false
    }) { Timeout = Timeout.InfiniteTimeSpan };

    internal Uri ReleaseNotesUrl => new($"{Releases}tag/v{ParseVersion(Version)}");

    // Ein Registrierungswert hält Version und Zeitpunkt zusammen. Ohne
    // Zeitpunkt bleibt nur diese Version bei automatischen Prüfungen ausgeblendet.
    internal string SkipPreference => Version;

    internal string RemindPreference(DateTime utcNow) =>
        FormattableString.Invariant($"{Version} {utcNow.AddDays(1).Ticks}");

    internal bool IsDeferred(string? preference, bool manual, DateTime utcNow)
    {
        if (manual || preference == null)
            return false;
        if (preference == SkipPreference)
            return true;
        var fields = preference.Split(' ');
        return fields.Length == 2 && fields[0] == Version &&
            long.TryParse(fields[1], System.Globalization.NumberStyles.None,
                System.Globalization.CultureInfo.InvariantCulture, out long remindAfter) &&
            remindAfter > utcNow.Ticks && remindAfter <= utcNow.AddDays(1).Ticks;
    }

    internal string FileName => $"Favenio-{Version}-windows-{Architecture}-Setup.exe";

    internal static System.Version ParseVersion(string? value) =>
        System.Version.TryParse(value, out var version) && version.Build >= 0 &&
        version.Revision == -1 && version.ToString() == value
            ? version : throw new InvalidDataException("Invalid update version.");

    internal static WindowsUpdate? Verify(byte[] data, string installed, string architecture, string publicKey)
    {
        if (data.Length > ManifestLimit)
            throw new InvalidDataException("Update information exceeds its size limit.");
        try
        {
            // Der Inhalt darf erst nach Prüfung der unveränderten Bytes ausgewertet werden.
            // Download-URLs, Dateinamen und Setup-Argumente bestimmt ausschließlich die App.
            var envelope = JsonSerializer.Deserialize<Envelope>(data, Json);
            if (envelope?.Payload == null || envelope.Signature is not { Length: 64 })
                throw new InvalidDataException("Invalid update signature envelope.");
            using var key = ECDsa.Create();
            var publicKeyBytes = Convert.FromBase64String(publicKey);
            key.ImportSubjectPublicKeyInfo(publicKeyBytes, out int read);
            if (read != publicKeyBytes.Length || key.ExportParameters(false).Curve.Oid.Value != P256Oid ||
                !key.VerifyData(envelope.Payload, envelope.Signature, HashAlgorithmName.SHA256,
                    DSASignatureFormat.IeeeP1363FixedFieldConcatenation))
                throw new InvalidDataException("Invalid update signature.");

            var manifest = JsonSerializer.Deserialize<Manifest>(envelope.Payload, Json);
            if (manifest == null || manifest.Schema != Schema)
                throw new InvalidDataException("Unknown update manifest format.");
            var x64 = ValidatePackage(manifest.X64);
            var arm64 = ValidatePackage(manifest.Arm64);
            var package = architecture switch
            {
                "x64" => x64,
                "arm64" => arm64,
                _ => throw new InvalidDataException("Unsupported update architecture.")
            };
            var candidate = ParseVersion(manifest.Version);
            return candidate > ParseVersion(installed)
                ? new(candidate.ToString(), architecture, package) : null;
        }
        catch (Exception error) when (error is JsonException or CryptographicException or FormatException)
        {
            throw new InvalidDataException("Unreadable update information.", error);
        }
    }

    private static UpdatePackage ValidatePackage(UpdatePackage? package)
    {
        if (package is not { Size: > 0 and <= PackageLimit, Sha256.Length: 64 } ||
            !package.Sha256.All(char.IsAsciiHexDigit))
            throw new InvalidDataException("Invalid update package.");
        return package;
    }

    internal static bool Allowed(Uri uri) => uri.IsAbsoluteUri && uri.Scheme == "https" && uri.IsDefaultPort &&
        uri.UserInfo.Length == 0 && uri.Fragment.Length == 0 &&
        uri.Host is "github.com" or "release-assets.githubusercontent.com" or "objects.githubusercontent.com";

    internal static async Task FetchAsync(HttpClient client, Uri url, Stream target, long limit, bool exactSize, CancellationToken token,
        IProgress<int>? progress = null)
    {
        for (int hop = 0; hop <= 5 && Allowed(url); hop++)
        {
            using var response = await client.GetAsync(url, HttpCompletionOption.ResponseHeadersRead, token)
                .ConfigureAwait(false);
            if ((int)response.StatusCode is 301 or 302 or 303 or 307 or 308 && response.Headers.Location is { } location)
            {
                url = new Uri(url, location);
                continue;
            }

            var length = response.Content.Headers.ContentLength;
            if (response.StatusCode != HttpStatusCode.OK || length > limit || (exactSize && length.HasValue && length != limit))
                throw new HttpRequestException("Unexpected update response.");

            using var source = await response.Content.ReadAsStreamAsync(token).ConfigureAwait(false);
            var buffer = new byte[81920];
            long total = 0;
            int last = -1;
            int count;
            while ((count = await source.ReadAsync(buffer, token).ConfigureAwait(false)) != 0)
            {
                total += count;
                if (total > limit)
                    throw new InvalidDataException("Update exceeds its size limit.");
                await target.WriteAsync(buffer.AsMemory(0, count), token).ConfigureAwait(false);
                int percent = (int)(100 * total / limit);
                if (progress != null && percent != last)
                {
                    progress.Report(percent);
                    last = percent;
                }
            }
            if (exactSize && total != limit)
                throw new InvalidDataException("Incomplete update package.");
            return;
        }
        throw new InvalidDataException("Disallowed update redirect.");
    }

    internal static async Task<WindowsUpdate?> CheckAsync(string installed, string architecture, CancellationToken token)
    {
        using var bytes = new MemoryStream();
        await FetchAsync(Client, new Uri(ManifestAddress), bytes, ManifestLimit, false, token).ConfigureAwait(false);
        return Verify(bytes.ToArray(), installed, architecture, PublicKey);
    }

    internal Task DownloadAsync(Stream destination, IProgress<int> progress, CancellationToken token)
    {
        var url = new Uri($"{Releases}download/v{Version}/{FileName}");
        return FetchAsync(Client, url, destination, Package.Size, true, token, progress);
    }

    internal async Task VerifyFileAsync(Stream input, CancellationToken token)
    {
        if (input.Length != Package.Size)
            throw new InvalidDataException("Unexpected update package size.");
        input.Position = 0;
        var hash = await SHA256.HashDataAsync(input, token).ConfigureAwait(false);
        if (!CryptographicOperations.FixedTimeEquals(hash, Convert.FromHexString(Package.Sha256)))
            throw new InvalidDataException("Unexpected update package hash.");
    }
}
