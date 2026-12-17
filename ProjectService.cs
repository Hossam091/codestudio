using System.Text.Json;

sealed class ProjectService
{
    private const string ManifestFile = ".codestudio-project.json";
    private readonly string _home = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
    private static readonly JsonSerializerOptions JsonOptions = new(JsonSerializerDefaults.Web) { WriteIndented = true };
    private readonly object _createLock = new();
    private readonly SemaphoreSlim _saveLock = new(1);

    public ProjectLocations GetLocations()
    {
        var options = new List<ProjectLocation>();
        Add(_home, "Home");
        Add(Path.Combine(_home, "Projects"), "Projects");
        Add(Path.Combine(_home, "source", "repos"), "Visual Studio Projects");
        Add(Path.Combine(_home, "Documents"), "Documents");
        Add(Path.Combine(_home, "Desktop"), "Desktop");
        Add(Path.Combine(_home, "Downloads"), "Downloads");
        var fallback = options.FirstOrDefault(x => x.Path == Path.Combine(_home, "Projects"))?.Path
            ?? options.FirstOrDefault(x => x.Path == Path.Combine(_home, "Documents"))?.Path
            ?? _home;
        return new ProjectLocations(fallback, options);

        void Add(string path, string label)
        {
            try
            {
                if (Directory.Exists(path))
                {
                    var full = Path.GetFullPath(path);
                    if (options.All(x => !string.Equals(x.Path, full, OperatingSystem.IsWindows() ? StringComparison.OrdinalIgnoreCase : StringComparison.Ordinal)))
                        options.Add(new ProjectLocation(full, label));
                }
            }
            catch (IOException) { }
            catch (UnauthorizedAccessException) { }
        }
    }

    public DirectoryBrowseResult Browse(string? requestedPath)
    {
        var current = string.IsNullOrWhiteSpace(requestedPath) ? _home : requestedPath.Trim();
        string fullPath;
        try { fullPath = Path.TrimEndingDirectorySeparator(Path.GetFullPath(current)); }
        catch (Exception e) when (e is ArgumentException or NotSupportedException or PathTooLongException)
        {
            throw new ProjectException("The folder path is not valid.");
        }
        if (!Directory.Exists(fullPath)) throw new ProjectException("That folder does not exist. Choose a folder on this machine.");
        var parent = Directory.GetParent(fullPath)?.FullName;
        var entries = new List<ProjectDirectory>();
        foreach (var path in Directory.EnumerateDirectories(fullPath).Take(800))
        {
            var directory = new DirectoryInfo(path);
            if ((directory.Attributes & FileAttributes.ReparsePoint) != 0) continue;
            entries.Add(new ProjectDirectory(directory.Name, directory.FullName));
        }
        entries.Sort((a, b) => StringComparer.OrdinalIgnoreCase.Compare(a.Name, b.Name));
        return new DirectoryBrowseResult(fullPath, Path.GetFileName(fullPath) is { Length: > 0 } name ? name : fullPath, parent, entries);
    }

    public ProjectDocument Create(CreateProjectRequest request)
    {
        lock (_createLock) return CreateCore(request);
    }

    private ProjectDocument CreateCore(CreateProjectRequest request)
    {
        var name = ValidateName(request.Name);
        var language = request.Language;
        if (language is not ("csharp" or "cpp")) throw new ProjectException("Choose the C# or the C++ template.");
        // A new project always starts from the template of its language, so a client that sends
        // no code, or an empty buffer, can never create an empty project file.
        var code = string.IsNullOrWhiteSpace(request.Code) ? DefaultTemplate(language) : request.Code;
        if (code.Length > 100_000) throw new ProjectException("The project could not be created: the file content is not valid.");

        var location = GetExistingDirectory(request.Location);
        var target = Path.GetFullPath(Path.Combine(location, name));
        if (!IsDirectChild(location, target)) throw new ProjectException("The project path is not valid.");
        if (Directory.Exists(target) || File.Exists(target) || Directory.EnumerateFileSystemEntries(location)
                .Any(path => string.Equals(Path.GetFileName(path), name, StringComparison.OrdinalIgnoreCase)))
            throw new ProjectException("A file or folder with that name already exists. Use another name or location.");

        // Build in a private sibling directory, then publish without replacing anything.
        var staging = Directory.CreateDirectory(Path.Combine(location, ".codestudio-create-" + Guid.NewGuid().ToString("N"))).FullName;
        try
        {
            var id = Guid.NewGuid().ToString("N");
            var filename = language == "csharp" ? "Program.cs" : "main.cpp";
            var now = DateTimeOffset.UtcNow;
            var manifest = new ProjectManifest(1, id, name, language, filename, now, now);
            File.WriteAllText(Path.Combine(staging, filename), code, new System.Text.UTF8Encoding(false));
            if (language == "csharp") WriteCSharpProject(staging, name);
            else WriteCppProject(staging, id);
            WriteManifest(staging, manifest);
            Directory.Move(staging, target);
            return ToDocument(target, manifest, code);
        }
        finally
        {
            try { if (Directory.Exists(staging)) Directory.Delete(staging, recursive: true); }
            catch (IOException) { }
            catch (UnauthorizedAccessException) { }
        }
    }

    // The same starting code the editor offers, used when a create request carries none.
    private static string DefaultTemplate(string language) => language == "cpp"
        ? "#include <iostream>\n\nusing namespace std;\n\nint main()\n{\n\n    return 0;\n}\n"
        : "using System;\nusing System.Collections.Generic;\nusing System.Linq;\nusing System.Text.RegularExpressions;\n\nnamespace HelloWorld\n{\n    public class Program\n    {\n        public static void Main(string[] args)\n        {\n\n        }\n    }\n}\n";

    public ProjectDocument Open(string path)
    {
        var directory = GetExistingDirectory(path);
        var manifest = ReadManifest(directory);
        var codePath = Path.Combine(directory, manifest.FileName);
        if (!File.Exists(codePath)) throw new ProjectException($"The project file {manifest.FileName} does not exist.");
        var code = File.ReadAllText(codePath);
        if (code.Length > 100_000) throw new ProjectException("The project file is larger than the allowed limit.");
        return ToDocument(directory, manifest, code);
    }

    public async Task SaveAsync(SaveProjectRequest request, CancellationToken cancellationToken)
    {
        await _saveLock.WaitAsync(cancellationToken);
        try { await SaveCoreAsync(request, cancellationToken); }
        finally { _saveLock.Release(); }
    }

    private static async Task SaveCoreAsync(SaveProjectRequest request, CancellationToken cancellationToken)
    {
        if (request.Code is null || request.Code.Length > 100_000) throw new ProjectException("The file is larger than the allowed limit.");
        var directory = GetExistingDirectory(request.Path);
        var manifest = ReadManifest(directory);
        if (!string.Equals(manifest.Id, request.Id, StringComparison.Ordinal))
            throw new ProjectException("The project could not be saved because its path changed. Reopen the project.");
        if (!string.Equals(manifest.FileName, manifest.Language == "csharp" ? "Program.cs" : "main.cpp", StringComparison.Ordinal))
            throw new ProjectException("The project file is not valid.");
        await AtomicWriteAsync(Path.Combine(directory, manifest.FileName), request.Code, cancellationToken);
        await AtomicWriteAsync(Path.Combine(directory, ManifestFile),
            JsonSerializer.Serialize(manifest with { UpdatedAt = DateTimeOffset.UtcNow }, JsonOptions), cancellationToken);
    }

    private static string ValidateName(string? value)
    {
        var name = value?.Trim();
        if (string.IsNullOrWhiteSpace(name)) throw new ProjectException("Enter a project name first.");
        if (name.Length > 80) throw new ProjectException("The project name is too long. The limit is 80 characters.");
        if (name is "." or ".." || name[^1] is '.' or ' ' || name.Any(c => char.IsControl(c) || "<>:\"/\\|?*".Contains(c)))
            throw new ProjectException("Use a valid folder name and avoid the characters / \\ : * ? \" < > |.");
        var reserved = name.Split('.')[0];
        if (reserved.Equals("CON", StringComparison.OrdinalIgnoreCase) || reserved.Equals("PRN", StringComparison.OrdinalIgnoreCase) ||
            reserved.Equals("AUX", StringComparison.OrdinalIgnoreCase) || reserved.Equals("NUL", StringComparison.OrdinalIgnoreCase) ||
            reserved.Length == 4 && (reserved.StartsWith("COM", StringComparison.OrdinalIgnoreCase) || reserved.StartsWith("LPT", StringComparison.OrdinalIgnoreCase)) && reserved[3] is >= '1' and <= '9')
            throw new ProjectException("That name is reserved by the operating system. Use another name.");
        return name;
    }

    private static string GetExistingDirectory(string? path)
    {
        if (string.IsNullOrWhiteSpace(path)) throw new ProjectException("Choose a location for the project.");
        string fullPath;
        try { fullPath = Path.TrimEndingDirectorySeparator(Path.GetFullPath(path.Trim())); }
        catch (Exception e) when (e is ArgumentException or NotSupportedException or PathTooLongException)
        {
            throw new ProjectException("The folder path is not valid.");
        }
        if (!Directory.Exists(fullPath)) throw new ProjectException("The selected folder does not exist or cannot be reached.");
        return fullPath;
    }

    private static bool IsDirectChild(string parent, string child) =>
        string.Equals(Path.GetDirectoryName(child), parent, OperatingSystem.IsWindows() ? StringComparison.OrdinalIgnoreCase : StringComparison.Ordinal);

    private static ProjectManifest ReadManifest(string directory)
    {
        var path = Path.Combine(directory, ManifestFile);
        if (!File.Exists(path)) throw new ProjectException("No CodeStudio project was found in this folder.");
        try
        {
            var manifest = JsonSerializer.Deserialize<ProjectManifest>(File.ReadAllText(path), JsonOptions);
            if (manifest is null || manifest.Version != 1 || string.IsNullOrWhiteSpace(manifest.Id) ||
                string.IsNullOrWhiteSpace(manifest.Name) || manifest.Language is not ("csharp" or "cpp") ||
                manifest.FileName != (manifest.Language == "csharp" ? "Program.cs" : "main.cpp"))
                throw new ProjectException("The project data is incomplete or not valid.");
            return manifest;
        }
        catch (JsonException) { throw new ProjectException("The project data could not be read."); }
    }

    private static ProjectDocument ToDocument(string directory, ProjectManifest manifest, string code) =>
        new(manifest.Id, manifest.Name, manifest.Language, manifest.FileName, directory, code, manifest.UpdatedAt);

    private static void WriteCSharpProject(string directory, string displayName)
    {
        var escaped = System.Security.SecurityElement.Escape(displayName) ?? "ConsoleApp";
        var file = Path.Combine(directory, displayName + ".csproj");
        File.WriteAllText(file,
            $"<Project Sdk=\"Microsoft.NET.Sdk\">\n  <PropertyGroup>\n    <OutputType>Exe</OutputType>\n    <TargetFramework>net10.0</TargetFramework>\n    <ImplicitUsings>enable</ImplicitUsings>\n    <Nullable>enable</Nullable>\n    <RootNamespace>CodeStudio.Project</RootNamespace>\n    <Product>{escaped}</Product>\n  </PropertyGroup>\n</Project>\n", new System.Text.UTF8Encoding(false));
    }

    private static void WriteCppProject(string directory, string id)
    {
        var target = "CodeStudioProject_" + id[..8];
        File.WriteAllText(Path.Combine(directory, "CMakeLists.txt"),
            $"cmake_minimum_required(VERSION 3.20)\nproject({target} LANGUAGES CXX)\nset(CMAKE_CXX_STANDARD 20)\nset(CMAKE_CXX_STANDARD_REQUIRED ON)\nadd_executable({target} main.cpp)\n", new System.Text.UTF8Encoding(false));
    }

    private static void WriteManifest(string directory, ProjectManifest manifest) =>
        File.WriteAllText(Path.Combine(directory, ManifestFile), JsonSerializer.Serialize(manifest, JsonOptions), new System.Text.UTF8Encoding(false));

    private static async Task AtomicWriteAsync(string path, string content, CancellationToken cancellationToken)
    {
        var temporary = Path.Combine(Path.GetDirectoryName(path)!, ".codestudio-" + Path.GetRandomFileName());
        try
        {
            await File.WriteAllTextAsync(temporary, content, new System.Text.UTF8Encoding(false), cancellationToken);
            File.Move(temporary, path, overwrite: true);
        }
        finally
        {
            try { if (File.Exists(temporary)) File.Delete(temporary); }
            catch (IOException) { }
        }
    }
}

sealed class ProjectException(string message) : Exception(message);
sealed record ProjectLocation(string Path, string Label);
sealed record ProjectLocations(string DefaultPath, IReadOnlyList<ProjectLocation> Locations);
sealed record ProjectDirectory(string Name, string Path);
sealed record DirectoryBrowseResult(string CurrentPath, string Name, string? ParentPath, IReadOnlyList<ProjectDirectory> Directories);
sealed record ProjectDocument(string Id, string Name, string Language, string FileName, string Path, string Code, DateTimeOffset UpdatedAt);
sealed record ProjectManifest(int Version, string Id, string Name, string Language, string FileName, DateTimeOffset CreatedAt, DateTimeOffset UpdatedAt);
