using System.Collections.Concurrent;
using System.Diagnostics;
using System.Net;
using System.Text;
using System.Text.Json;
using System.Threading.Channels;
using Microsoft.CodeAnalysis;
using Microsoft.CodeAnalysis.CSharp;
using Microsoft.CodeAnalysis.CSharp.Syntax;

var builder = WebApplication.CreateBuilder(args);
builder.WebHost.UseUrls("http://127.0.0.1:5050");
builder.Services.AddSingleton<CompilerService>();
builder.Services.AddSingleton<RunManager>();
builder.Services.AddSingleton<ProjectService>();
builder.Services.ConfigureHttpJsonOptions(o => o.SerializerOptions.PropertyNamingPolicy = JsonNamingPolicy.CamelCase);
var app = builder.Build();
app.UseDefaultFiles();
app.UseStaticFiles(new StaticFileOptions
{
    OnPrepareResponse = ctx =>
    {
        if (ctx.File.PhysicalPath?.Contains("/vendor/") == true)
            ctx.Context.Response.Headers.CacheControl = "public,max-age=604800";
    }
});

app.MapGet("/api/health", () => new { status = "ready", csharp = ".NET 10", cpp = "GCC 15 · C++20" });
app.MapGet("/api/projects/locations", (ProjectService projects) => Results.Ok(projects.GetLocations()));
app.MapGet("/api/projects/browse", (string? path, ProjectService projects) =>
{
    try { return Results.Ok(projects.Browse(path)); }
    catch (ProjectException e) { return Results.BadRequest(new { error = e.Message }); }
    catch (UnauthorizedAccessException) { return Results.Json(new { error = "You do not have permission to view this folder." }, statusCode: 403); }
    catch (IOException) { return Results.BadRequest(new { error = "This folder could not be opened." }); }
});
app.MapPost("/api/projects/create", (CreateProjectRequest request, ProjectService projects, HttpContext context) =>
{
    if (!IsLocalRequest(context)) return Results.StatusCode(403);
    try { return Results.Ok(projects.Create(request)); }
    catch (ProjectException e) { return Results.BadRequest(new { error = e.Message }); }
    catch (UnauthorizedAccessException) { return Results.Json(new { error = "You do not have permission to create a project in this location." }, statusCode: 403); }
    catch (IOException) { return Results.BadRequest(new { error = "The project could not be created. Check folder permissions and free space." }); }
});
app.MapPost("/api/projects/open", (OpenProjectRequest request, ProjectService projects, HttpContext context) =>
{
    if (!IsLocalRequest(context)) return Results.StatusCode(403);
    try { return Results.Ok(projects.Open(request.Path)); }
    catch (ProjectException e) { return Results.BadRequest(new { error = e.Message }); }
    catch (UnauthorizedAccessException) { return Results.Json(new { error = "You do not have permission to open this project." }, statusCode: 403); }
    catch (IOException) { return Results.BadRequest(new { error = "The project files could not be read." }); }
});
app.MapPost("/api/projects/save", async (SaveProjectRequest request, ProjectService projects, HttpContext context) =>
{
    if (!IsLocalRequest(context)) return Results.StatusCode(403);
    try
    {
        await projects.SaveAsync(request, context.RequestAborted);
        return Results.Ok(new { saved = true });
    }
    catch (ProjectException e) { return Results.BadRequest(new { error = e.Message }); }
    catch (UnauthorizedAccessException) { return Results.Json(new { error = "You do not have permission to save this project." }, statusCode: 403); }
    catch (IOException) { return Results.BadRequest(new { error = "The project could not be saved to disk." }); }
});
app.MapPost("/api/analyze", async (CodeRequest request, CompilerService compiler, HttpContext context) =>
{
    if (Validate(request) is { } error) return Results.BadRequest(new { error });
    try
    {
        return Results.Ok(new { diagnostics = await compiler.AnalyzeAsync(request, context.RequestAborted) });
    }
    catch (OperationCanceledException) { return Results.StatusCode(499); }
});

app.MapPost("/api/completions", (CompletionRequest request, CompilerService compiler) =>
{
    if (request.Code.Length > 100_000) return Results.BadRequest();
    return Results.Ok(compiler.Complete(request));
});
app.MapPost("/api/format", (CompletionRequest request) =>
{
    if (request.Code.Length > 100_000) return Results.BadRequest();
    var root = CSharpSyntaxTree.ParseText(request.Code).GetRoot();
    return Results.Ok(new { code = root.NormalizeWhitespace(indentation: "    ", eol: "\n").ToFullString() });
});

app.MapPost("/api/run", async (CodeRequest request, HttpContext context, RunManager manager) =>
{
    if (Validate(request) is { } error)
    {
        context.Response.StatusCode = 400;
        await context.Response.WriteAsJsonAsync(new { error });
        return;
    }
    context.Response.ContentType = "text/event-stream";
    context.Response.Headers.CacheControl = "no-cache";
    context.Response.Headers["X-Accel-Buffering"] = "no";
    using var session = manager.Create(request, context.RequestAborted);
    try
    {
        await foreach (var item in session.Events.Reader.ReadAllAsync(context.RequestAborted))
        {
            await context.Response.WriteAsync($"data: {JsonSerializer.Serialize(item, JsonOptions.Web)}\n\n", context.RequestAborted);
            await context.Response.Body.FlushAsync(context.RequestAborted);
        }
    }
    catch (OperationCanceledException) { }
});

app.MapPost("/api/runs/{id}/input", async (string id, InputRequest input, RunManager manager) =>
{
    if (input.Text.Length > 64_000) return Results.BadRequest();
    if (!manager.Sessions.TryGetValue(id, out var session)) return Results.NotFound();
    try
    {
        await session.InputAsync(input.Text, input.Close);
        return Results.Ok();
    }
    catch (InvalidOperationException) { return Results.Conflict(new { error = "Input is not available right now." }); }
    catch (IOException) { return Results.Conflict(new { error = "The program has ended or its input is closed." }); }
});
app.MapPost("/api/runs/{id}/stop", (string id, RunManager manager) =>
{
    if (!manager.Sessions.TryGetValue(id, out var session)) return Results.NotFound();
    session.Stop();
    return Results.Ok();
});
app.Run();

static string? Validate(CodeRequest request) => request.Language is not ("csharp" or "cpp")
    ? "That language is not supported." : request.Code.Length > 100_000 ? "Code is limited to 100,000 characters."
    : request.Input.Length > 64_000 ? "The input is larger than the allowed limit." : null;

static bool IsLocalRequest(HttpContext context)
{
    if (!context.Request.Headers.TryGetValue("Origin", out var origin) || string.IsNullOrWhiteSpace(origin)) return true;
    if (!Uri.TryCreate(origin.ToString(), UriKind.Absolute, out var uri)) return false;
    var originHost = uri.Host.Equals("localhost", StringComparison.OrdinalIgnoreCase) ||
        IPAddress.TryParse(uri.Host, out var address) && IPAddress.IsLoopback(address);
    var requestHost = context.Request.Host.Host.Equals("localhost", StringComparison.OrdinalIgnoreCase) ||
        IPAddress.TryParse(context.Request.Host.Host, out var requestAddress) && IPAddress.IsLoopback(requestAddress);
    return originHost && requestHost && uri.Port == context.Request.Host.Port;
}

record CodeRequest(string Language, string Code, string Input = "", bool CloseInput = false, int Timeout = 60);
record InputRequest(string Text, bool Close = false);
record CompletionRequest(string Code, int Offset);
record CodeDiagnostic(string Severity, string Code, string Message, int Line, int Column, int EndLine, int EndColumn);
record RunEvent(string Type, object Data);
record CreateProjectRequest(string Name, string Location, string Language, string Code);
record OpenProjectRequest(string Path);
record SaveProjectRequest(string Path, string Id, string Code);
static class JsonOptions { public static readonly JsonSerializerOptions Web = new(JsonSerializerDefaults.Web); }

sealed class CompilerService
{
    private readonly SemaphoreSlim _analysisSlots = new(2);
    private static readonly MetadataReference[] References = ((string)AppContext.GetData("TRUSTED_PLATFORM_ASSEMBLIES")!)
        .Split(Path.PathSeparator).Select(p => MetadataReference.CreateFromFile(p)).ToArray();
    private static readonly SyntaxTree GlobalUsings = CSharpSyntaxTree.ParseText(
        "global using System; global using System.Collections.Generic; global using System.Linq; global using System.Threading.Tasks;", path: "GlobalUsings.g.cs");

    private static CSharpCompilation Compilation(string code) => CSharpCompilation.Create(
        "Program", [GlobalUsings, CSharpSyntaxTree.ParseText(code, path: "Program.cs", encoding: Encoding.UTF8)], References,
        new CSharpCompilationOptions(OutputKind.ConsoleApplication, optimizationLevel: OptimizationLevel.Release,
            nullableContextOptions: NullableContextOptions.Enable));

    public async Task<CodeDiagnostic[]> AnalyzeAsync(CodeRequest request, CancellationToken ct)
    {
        await _analysisSlots.WaitAsync(ct);
        try
        {
            if (request.Language == "csharp")
                return await Task.Run(() => ConvertDiagnostics(Compilation(request.Code).GetDiagnostics(ct)), ct);
            using var process = StartProcess("g++", ["-x", "c++", "-std=c++20", "-Wall", "-Wextra", "-fdiagnostics-format=json", "-fsyntax-only", "-"], Directory.GetCurrentDirectory());
            using var timeout = CancellationTokenSource.CreateLinkedTokenSource(ct);
            timeout.CancelAfter(TimeSpan.FromSeconds(12));
            using var kill = timeout.Token.Register(() => Kill(process));
            var errors = process.StandardError.ReadToEndAsync(timeout.Token);
            await process.StandardInput.WriteAsync(request.Code.AsMemory(), timeout.Token);
            process.StandardInput.Close();
            await process.WaitForExitAsync(timeout.Token);
            return ParseGcc(await errors);
        }
        finally { _analysisSlots.Release(); }
    }

    public async Task<(bool Success, CodeDiagnostic[] Diagnostics, string Executable)> BuildAsync(CodeRequest request, string directory, CancellationToken ct)
    {
        if (request.Language == "csharp")
        {
            var file = Path.Combine(directory, "Program.dll");
            var result = await Task.Run(() =>
            {
                using var output = File.Create(file);
                return Compilation(request.Code).Emit(output, cancellationToken: ct);
            }, ct);
            await File.WriteAllTextAsync(Path.Combine(directory, "Program.runtimeconfig.json"),
                JsonSerializer.Serialize(new { runtimeOptions = new { tfm = "net10.0", framework = new { name = "Microsoft.NETCore.App", version = Environment.Version.ToString() } } }), ct);
            return (result.Success, ConvertDiagnostics(result.Diagnostics), file);
        }
        var source = Path.Combine(directory, "main.cpp");
        var executable = Path.Combine(directory, "program");
        await File.WriteAllTextAsync(source, request.Code, ct);
        using var process = StartProcess("g++", ["-std=c++20", "-O0", "-Wall", "-Wextra", "-fdiagnostics-format=json", source, "-o", executable], directory);
        using var kill = ct.Register(() => Kill(process));
        var errors = process.StandardError.ReadToEndAsync(ct);
        var outputTask = process.StandardOutput.ReadToEndAsync(ct);
        await process.WaitForExitAsync(ct);
        var errorText = await errors;
        await outputTask;
        var diagnostics = ParseGcc(errorText);
        if (process.ExitCode != 0 && diagnostics.All(d => d.Severity != "error"))
            diagnostics = [.. diagnostics, new("error", "LINK", errorText.Trim(), 1, 1, 1, 2)];
        return (process.ExitCode == 0, diagnostics, executable);
    }

    public object[] Complete(CompletionRequest request)
    {
        if (request.Offset < 1 || request.Offset > request.Code.Length) return [];
        var compilation = Compilation(request.Code);
        var tree = compilation.SyntaxTrees.Last();
        var root = tree.GetRoot();
        var token = root.FindToken(Math.Max(0, request.Offset - 1));
        var access = token.Parent?.AncestorsAndSelf().OfType<MemberAccessExpressionSyntax>().FirstOrDefault();
        if (access is null) return [];
        var semantic = compilation.GetSemanticModel(tree);
        var symbol = semantic.GetSymbolInfo(access.Expression).Symbol;
        var type = symbol as INamedTypeSymbol ?? semantic.GetTypeInfo(access.Expression).Type as INamedTypeSymbol;
        if (type is null) return [];
        return type.GetMembers().Where(m => m.DeclaredAccessibility == Accessibility.Public && !m.IsImplicitlyDeclared && m.Kind is SymbolKind.Method or SymbolKind.Property or SymbolKind.Field)
            .Where(m => symbol is not INamedTypeSymbol || m.IsStatic)
            .Where(m => m is not IMethodSymbol method || method.MethodKind == MethodKind.Ordinary)
            .GroupBy(m => m.Name).Select(g => (object)new
            {
                label = g.Key,
                detail = g.First().ToDisplayString(SymbolDisplayFormat.MinimallyQualifiedFormat),
                kind = g.First().Kind == SymbolKind.Method ? "method" : "property",
                insertText = g.First() is IMethodSymbol ? g.Key + "($0)" : g.Key
            }).Take(100).ToArray();
    }

    private static CodeDiagnostic[] ConvertDiagnostics(IEnumerable<Diagnostic> diagnostics) => diagnostics
        .Where(d => d.Severity is DiagnosticSeverity.Error or DiagnosticSeverity.Warning && d.Location.SourceTree?.FilePath != "GlobalUsings.g.cs")
        .Select(d =>
        {
            var span = d.Location.GetLineSpan();
            return new CodeDiagnostic(d.Severity == DiagnosticSeverity.Error ? "error" : "warning", d.Id, d.GetMessage(),
                span.StartLinePosition.Line + 1, span.StartLinePosition.Character + 1,
                span.EndLinePosition.Line + 1, Math.Max(span.EndLinePosition.Character + 1, span.StartLinePosition.Character + 2));
        }).Take(100).ToArray();

    private static CodeDiagnostic[] ParseGcc(string text)
    {
        try
        {
            var start = text.IndexOf('[');
            var end = text.LastIndexOf(']');
            if (start < 0 || end < start) return [];
            using var doc = JsonDocument.Parse(text[start..(end + 1)]);
            var list = new List<CodeDiagnostic>();
            void Add(JsonElement item)
            {
                var kind = item.GetProperty("kind").GetString()!;
                if (kind is "error" or "fatal error" or "warning")
                {
                    int line = 1, column = 1, endColumn = 2;
                    var locations = item.GetProperty("locations");
                    if (locations.GetArrayLength() > 0 && locations[0].TryGetProperty("caret", out var caret))
                    {
                        line = Math.Max(1, caret.GetProperty("line").GetInt32());
                        column = Math.Max(1, caret.GetProperty("column").GetInt32());
                        endColumn = column + 1;
                        if (locations[0].TryGetProperty("finish", out var finish)) endColumn = Math.Max(endColumn, finish.GetProperty("column").GetInt32() + 1);
                    }
                    list.Add(new(kind == "warning" ? "warning" : "error", item.TryGetProperty("option", out var option) ? option.GetString()! : "GCC", item.GetProperty("message").GetString()!, line, column, line, endColumn));
                }
                if (item.TryGetProperty("children", out var children)) foreach (var child in children.EnumerateArray()) Add(child);
            }
            foreach (var item in doc.RootElement.EnumerateArray()) Add(item);
            return list.Take(100).ToArray();
        }
        catch (JsonException) { return []; }
    }

    public static Process StartProcess(string file, IEnumerable<string> args, string directory)
    {
        var start = new ProcessStartInfo(file)
        {
            WorkingDirectory = directory, RedirectStandardInput = true, RedirectStandardOutput = true,
            RedirectStandardError = true, UseShellExecute = false, CreateNoWindow = true,
            StandardOutputEncoding = Encoding.UTF8, StandardErrorEncoding = Encoding.UTF8
        };
        foreach (var arg in args) start.ArgumentList.Add(arg);
        start.Environment["DOTNET_NOLOGO"] = "1";
        start.Environment["DOTNET_CLI_TELEMETRY_OPTOUT"] = "1";
        start.Environment["LANG"] = "C.UTF-8";
        return Process.Start(start) ?? throw new InvalidOperationException("The compiler could not be started.");
    }
    public static void Kill(Process? process)
    {
        try { if (process is { HasExited: false }) process.Kill(entireProcessTree: true); }
        catch (InvalidOperationException) { }
        catch (System.ComponentModel.Win32Exception) { }
    }
}

sealed class RunManager(CompilerService compiler)
{
    public ConcurrentDictionary<string, RunSession> Sessions { get; } = new();
    private readonly SemaphoreSlim _slots = new(3);
    public RunSession Create(CodeRequest request, CancellationToken ct)
    {
        var session = new RunSession(request, compiler, _slots, ct);
        Sessions[session.Id] = session;
        _ = Execute();
        return session;
        async Task Execute()
        {
            try { await session.ExecuteAsync(); }
            finally { Sessions.TryRemove(session.Id, out _); }
        }
    }
}

sealed class RunSession(CodeRequest request, CompilerService compiler, SemaphoreSlim slots, CancellationToken aborted) : IDisposable
{
    public string Id { get; } = Guid.NewGuid().ToString("N");
    public Channel<RunEvent> Events { get; } = Channel.CreateBounded<RunEvent>(new BoundedChannelOptions(256) { SingleReader = true, FullMode = BoundedChannelFullMode.Wait });
    private readonly CancellationTokenSource _cts = CancellationTokenSource.CreateLinkedTokenSource(aborted);
    private readonly SemaphoreSlim _inputLock = new(1);
    private Process? _process;
    private bool _inputClosed;
    private bool _stopped;
    private int _outputLength;

    private async ValueTask Send(string type, object data) => await Events.Writer.WriteAsync(new(type, data), _cts.Token);

    public async Task ExecuteAsync()
    {
        var directory = Path.Combine(Path.GetTempPath(), "codestudio-runs", Id);
        var acquired = false;
        var watch = Stopwatch.StartNew();
        try
        {
            await Send("started", new { id = Id });
            await Send("status", new { phase = "building", message = "Building..." });
            _cts.CancelAfter(TimeSpan.FromSeconds(20));
            await slots.WaitAsync(_cts.Token);
            acquired = true;
            Directory.CreateDirectory(directory);
            var build = await compiler.BuildAsync(request, directory, _cts.Token);
            await Send("diagnostics", build.Diagnostics);
            if (!build.Success)
            {
                await Send("exit", new { code = 1, elapsed = watch.ElapsedMilliseconds, reason = "build-error" });
                return;
            }
            _cts.CancelAfter(TimeSpan.FromSeconds(Math.Clamp(request.Timeout, 5, 120)));
            _process = request.Language == "csharp"
                ? CompilerService.StartProcess("dotnet", [build.Executable], directory)
                : CompilerService.StartProcess(build.Executable, [], directory);
            using var kill = _cts.Token.Register(() => CompilerService.Kill(_process));
            await Send("status", new { phase = "running", message = "Build succeeded. Starting the program...", buildTime = watch.ElapsedMilliseconds });
            var stdout = Pump(_process.StandardOutput, "stdout");
            var stderr = Pump(_process.StandardError, "stderr");
            if (request.Input.Length > 0 || request.CloseInput)
                await InputAsync(request.Input, request.CloseInput);
            await _process.WaitForExitAsync(_cts.Token);
            await Task.WhenAll(stdout, stderr);
            await Send("exit", new { code = _process.ExitCode, elapsed = watch.ElapsedMilliseconds, reason = "completed" });
        }
        catch (OperationCanceledException)
        {
            Events.Writer.TryWrite(new("exit", new { code = -1, elapsed = watch.ElapsedMilliseconds, reason = _stopped ? "stopped" : aborted.IsCancellationRequested ? "disconnected" : "timeout" }));
        }
        catch (Exception e)
        {
            CompilerService.Kill(_process);
            Events.Writer.TryWrite(new("error", new { message = e is System.ComponentModel.Win32Exception ? "The compiler is not available on this machine." : "The program could not be started: " + e.Message }));
            Events.Writer.TryWrite(new("exit", new { code = -1, elapsed = watch.ElapsedMilliseconds, reason = "error" }));
        }
        finally
        {
            CompilerService.Kill(_process);
            _process?.Dispose();
            _process = null;
            Events.Writer.TryComplete();
            if (acquired) slots.Release();
            try { if (Directory.Exists(directory)) Directory.Delete(directory, true); } catch (IOException) { }
        }
    }

    private async Task Pump(StreamReader reader, string type)
    {
        var buffer = new char[1024];
        int count;
        while ((count = await reader.ReadAsync(buffer.AsMemory(), _cts.Token)) > 0)
        {
            if (Interlocked.Add(ref _outputLength, count) > 256_000)
            {
                await Send("error", new { message = "Output reached the limit (256 KB). The program was stopped." });
                _stopped = true;
                _cts.Cancel();
                return;
            }
            await Send(type, new { text = new string(buffer, 0, count) });
        }
    }

    public async Task InputAsync(string text, bool close)
    {
        await _inputLock.WaitAsync();
        try
        {
            if (_process is null || _process.HasExited || _inputClosed) throw new InvalidOperationException();
            if (text.Length > 0)
            {
                await _process.StandardInput.WriteAsync(text);
                if (!text.EndsWith('\n')) await _process.StandardInput.WriteLineAsync();
                await _process.StandardInput.FlushAsync();
            }
            if (close) { _process.StandardInput.Close(); _inputClosed = true; }
        }
        finally { _inputLock.Release(); }
    }
    public void Stop() { _stopped = true; _cts.Cancel(); }
    public void Dispose() { _cts.Cancel(); _cts.Dispose(); }
}
