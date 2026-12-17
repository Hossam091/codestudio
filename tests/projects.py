"""Filesystem-backed project integration checks; run against the local server."""
import concurrent.futures
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import urllib.error
import urllib.parse
import urllib.request

BASE = sys.argv[1] if len(sys.argv) > 1 else "http://127.0.0.1:5050"


def request(path, payload=None, expected=200):
    req = urllib.request.Request(BASE + path)
    if payload is not None:
        req.data = json.dumps(payload).encode()
        req.add_header("Content-Type", "application/json")
    try:
        response = urllib.request.urlopen(req, timeout=20)
    except urllib.error.HTTPError as error:
        response = error
    with response:
        result = json.load(response)
        assert response.status == expected, (response.status, result)
        return result


with tempfile.TemporaryDirectory(prefix="codestudio-projects-", dir="/tmp/opencode") as temp:
    root = Path(temp)
    source = {
        "csharp": 'using System;\nConsole.WriteLine("Saved project ✓");\n',
        "cpp": '#include <iostream>\nint main(){std::cout << "Saved project ✓" << std::endl;}\n',
    }
    for language, code in source.items():
        name = "Café project " + language
        payload = dict(name=name, location=temp + "/", language=language, code=code)
        project = request("/api/projects/create", payload)
        directory = root / name
        assert project["path"] == str(directory)
        assert (directory / project["fileName"]).read_text() == code
        assert json.loads((directory / ".codestudio-project.json").read_text())["id"] == project["id"]
        assert request("/api/projects/open", {"path": str(directory)})["code"] == code

        # A duplicate must not overwrite even one existing byte.
        request("/api/projects/create", {**payload, "code": "overwritten"}, 400)
        assert (directory / project["fileName"]).read_text() == code
        request("/api/projects/save", dict(path=str(directory), id="wrong", code="overwritten"), 400)
        assert (directory / project["fileName"]).read_text() == code
        edited = code + "// saved from editor\n"
        request("/api/projects/save", dict(path=str(directory), id=project["id"], code=edited))
        assert (directory / project["fileName"]).read_text() == edited
        assert request("/api/projects/open", {"path": str(directory)})["code"] == edited

        # Templates must also build as ordinary projects outside the web editor.
        if language == "csharp":
            result = subprocess.run(["dotnet", "run", "--project", str(directory / (name + ".csproj"))], capture_output=True, text=True, timeout=60)
        else:
            assert (directory / "CMakeLists.txt").exists()
            executable = directory / "program"
            subprocess.run(["g++", "-std=c++20", str(directory / "main.cpp"), "-o", str(executable)], check=True, capture_output=True, timeout=30)
            result = subprocess.run([str(executable)], capture_output=True, text=True, timeout=10)
        assert result.returncode == 0 and "Saved project ✓" in result.stdout, (result.stdout, result.stderr)
        print("PASS create, save, reopen, preserve existing files, native build:", language)

    browse = request("/api/projects/browse?path=" + urllib.parse.quote(temp + "/"))
    assert browse["currentPath"] == temp and len(browse["directories"]) == 2
    for name in ["", "../escape", "bad/name", "CON", "name."]:
        request("/api/projects/create", dict(name=name, location=temp, language="cpp", code=source["cpp"]), 400)
    existing = root / "existing"
    existing.mkdir()
    (existing / "important.txt").write_text("keep me")
    request("/api/projects/create", dict(name="existing", location=temp, language="cpp", code=source["cpp"]), 400)
    assert (existing / "important.txt").read_text() == "keep me"
    request("/api/projects/open", {"path": str(existing)}, 400)
    print("PASS browse, invalid names, existing directory protection")

    def create_concurrently(index):
        payload = dict(name="Concurrent", location=temp, language="cpp", code=source["cpp"] + f"// request {index}\n")
        try:
            return request("/api/projects/create", payload)
        except AssertionError as error:
            assert error.args[0][0] == 400, error
            return None

    with concurrent.futures.ThreadPoolExecutor(max_workers=4) as pool:
        results = list(pool.map(create_concurrently, range(4)))
    winners = [project for project in results if project]
    assert len(winners) == 1, results
    assert (root / "Concurrent" / "main.cpp").read_text() == winners[0]["code"]
    assert not list(root.glob(".codestudio-create-*"))
    print("PASS concurrent creation is non-destructive")

print("All project integration checks passed.")
