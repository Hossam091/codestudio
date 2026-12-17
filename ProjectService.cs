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
        Add(_home, "المجلد الرئيسي");
        Add(Path.Combine(_home, "Projects"), "Projects");
        Add(Path.Combine(_home, "source", "repos"), "Visual Studio Projects");
        Add(Path.Combine(_home, "Documents"), "المستندات");
        Add(Path.Combine(_home, "Desktop"), "سطح المكتب");
        Add(Path.Combine(_home, "Downloads"), "التنزيلات");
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
            throw new ProjectException("مسار المجلد غير صالح.");
        }
        if (!Directory.Exists(fullPath)) throw new ProjectException("المجلد غير موجود. اختاري مجلدًا موجودًا على جهازك.");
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
        if (language is not ("csharp" or "cpp")) throw new ProjectException("اختاري قالب C# أو C++.");
        if (request.Code is null || request.Code.Length > 100_000) throw new ProjectException("تعذّر إنشاء المشروع: محتوى الملف غير صالح.");

        var location = GetExistingDirectory(request.Location);
        var target = Path.GetFullPath(Path.Combine(location, name));
        if (!IsDirectChild(location, target)) throw new ProjectException("مسار المشروع غير صالح.");
        if (Directory.Exists(target) || File.Exists(target) || Directory.EnumerateFileSystemEntries(location)
                .Any(path => string.Equals(Path.GetFileName(path), name, StringComparison.OrdinalIgnoreCase)))
            throw new ProjectException("يوجد ملف أو مجلد بهذا الاسم بالفعل. اختاري اسمًا آخر أو مكانًا مختلفًا.");

        // Build in a private sibling directory, then publish without replacing anything.
        var staging = Directory.CreateDirectory(Path.Combine(location, ".codestudio-create-" + Guid.NewGuid().ToString("N"))).FullName;
        try
        {
            var id = Guid.NewGuid().ToString("N");
            var filename = language == "csharp" ? "Program.cs" : "main.cpp";
            var now = DateTimeOffset.UtcNow;
            var manifest = new ProjectManifest(1, id, name, language, filename, now, now);
            File.WriteAllText(Path.Combine(staging, filename), request.Code, new System.Text.UTF8Encoding(false));
            if (language == "csharp") WriteCSharpProject(staging, name);
            else WriteCppProject(staging, id);
            WriteManifest(staging, manifest);
            Directory.Move(staging, target);
            return ToDocument(target, manifest, request.Code);
        }
        finally
        {
            try { if (Directory.Exists(staging)) Directory.Delete(staging, recursive: true); }
            catch (IOException) { }
            catch (UnauthorizedAccessException) { }
        }
    }

    public ProjectDocument Open(string path)
    {
        var directory = GetExistingDirectory(path);
        var manifest = ReadManifest(directory);
        var codePath = Path.Combine(directory, manifest.FileName);
        if (!File.Exists(codePath)) throw new ProjectException($"ملف المشروع {manifest.FileName} غير موجود.");
        var code = File.ReadAllText(codePath);
        if (code.Length > 100_000) throw new ProjectException("حجم ملف المشروع يتجاوز الحد المسموح.");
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
        if (request.Code is null || request.Code.Length > 100_000) throw new ProjectException("حجم الملف يتجاوز الحد المسموح.");
        var directory = GetExistingDirectory(request.Path);
        var manifest = ReadManifest(directory);
        if (!string.Equals(manifest.Id, request.Id, StringComparison.Ordinal))
            throw new ProjectException("تعذّر حفظ المشروع لأن مساره تغيّر. أعيدي فتح المشروع.");
        if (!string.Equals(manifest.FileName, manifest.Language == "csharp" ? "Program.cs" : "main.cpp", StringComparison.Ordinal))
            throw new ProjectException("ملف المشروع غير صالح.");
        await AtomicWriteAsync(Path.Combine(directory, manifest.FileName), request.Code, cancellationToken);
        await AtomicWriteAsync(Path.Combine(directory, ManifestFile),
            JsonSerializer.Serialize(manifest with { UpdatedAt = DateTimeOffset.UtcNow }, JsonOptions), cancellationToken);
    }

    private static string ValidateName(string? value)
    {
        var name = value?.Trim();
        if (string.IsNullOrWhiteSpace(name)) throw new ProjectException("اكتبي اسمًا للمشروع أولًا.");
        if (name.Length > 80) throw new ProjectException("اسم المشروع طويل جدًا. الحد الأقصى 80 حرفًا.");
        if (name is "." or ".." || name[^1] is '.' or ' ' || name.Any(c => char.IsControl(c) || "<>:\"/\\|?*".Contains(c)))
            throw new ProjectException("استخدمي اسمًا صالحًا للمجلد؛ وتجنّبي الرموز / \\ : * ? \" < > |.");
        var reserved = name.Split('.')[0];
        if (reserved.Equals("CON", StringComparison.OrdinalIgnoreCase) || reserved.Equals("PRN", StringComparison.OrdinalIgnoreCase) ||
            reserved.Equals("AUX", StringComparison.OrdinalIgnoreCase) || reserved.Equals("NUL", StringComparison.OrdinalIgnoreCase) ||
            reserved.Length == 4 && (reserved.StartsWith("COM", StringComparison.OrdinalIgnoreCase) || reserved.StartsWith("LPT", StringComparison.OrdinalIgnoreCase)) && reserved[3] is >= '1' and <= '9')
            throw new ProjectException("هذا الاسم محجوز من نظام التشغيل. اختاري اسمًا آخر.");
        return name;
    }

    private static string GetExistingDirectory(string? path)
    {
        if (string.IsNullOrWhiteSpace(path)) throw new ProjectException("اختاري مكانًا للمشروع.");
        string fullPath;
        try { fullPath = Path.TrimEndingDirectorySeparator(Path.GetFullPath(path.Trim())); }
        catch (Exception e) when (e is ArgumentException or NotSupportedException or PathTooLongException)
        {
            throw new ProjectException("مسار المجلد غير صالح.");
        }
        if (!Directory.Exists(fullPath)) throw new ProjectException("المجلد المختار غير موجود أو لا يمكن الوصول إليه.");
        return fullPath;
    }

    private static bool IsDirectChild(string parent, string child) =>
        string.Equals(Path.GetDirectoryName(child), parent, OperatingSystem.IsWindows() ? StringComparison.OrdinalIgnoreCase : StringComparison.Ordinal);

    private static ProjectManifest ReadManifest(string directory)
    {
        var path = Path.Combine(directory, ManifestFile);
        if (!File.Exists(path)) throw new ProjectException("لم يتم العثور على مشروع كود ستوديو في هذا المجلد.");
        try
        {
            var manifest = JsonSerializer.Deserialize<ProjectManifest>(File.ReadAllText(path), JsonOptions);
            if (manifest is null || manifest.Version != 1 || string.IsNullOrWhiteSpace(manifest.Id) ||
                string.IsNullOrWhiteSpace(manifest.Name) || manifest.Language is not ("csharp" or "cpp") ||
                manifest.FileName != (manifest.Language == "csharp" ? "Program.cs" : "main.cpp"))
                throw new ProjectException("بيانات المشروع غير مكتملة أو غير صالحة.");
            return manifest;
        }
        catch (JsonException) { throw new ProjectException("تعذّر قراءة بيانات المشروع."); }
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
