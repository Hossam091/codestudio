"""Integration checks against a running Code Studio server; Python standard library only.

Run: python3 tests/smoke.py [http://127.0.0.1:5050]
"""
import json
import sys
import urllib.request

BASE = sys.argv[1] if len(sys.argv) > 1 else "http://127.0.0.1:5050"
passed = 0


def post(path, payload):
    request = urllib.request.Request(
        BASE + path,
        json.dumps(payload).encode(),
        {"Content-Type": "application/json"},
    )
    return urllib.request.urlopen(request, timeout=35)


def json_post(path, payload):
    with post(path, payload) as response:
        return json.load(response)


def run(language, code, on_running=None, **options):
    events = []
    run_id = None
    with post("/api/run", {"language": language, "code": code, **options}) as response:
        for line in response:
            if not line.startswith(b"data: "):
                continue
            event = json.loads(line[6:])
            events.append(event)
            if event["type"] == "started":
                run_id = event["data"]["id"]
            if event["type"] == "status" and event["data"]["phase"] == "running" and on_running:
                on_running(run_id)
    exits = [e["data"] for e in events if e["type"] == "exit"]
    assert len(exits) == 1, events
    output = "".join(e["data"]["text"] for e in events if e["type"] == "stdout")
    errors = "".join(e["data"]["text"] for e in events if e["type"] == "stderr")
    return output, errors, exits[0]


def check(name, fn):
    global passed
    fn()
    passed += 1
    print("PASS", name)


def valid_analysis():
    for language, code in [
        ("csharp", 'Console.WriteLine("ready");'),
        ("cpp", "int main() { return 0; }"),
    ]:
        assert json_post("/api/analyze", {"language": language, "code": code})["diagnostics"] == []


def diagnostics():
    errors = json_post("/api/analyze", {"language": "csharp", "code": 'using System;\nint value = "oops";\nConsole.WriteLine(value);'})["diagnostics"]
    assert any(e["code"] == "CS0029" and e["line"] == 2 for e in errors), errors
    errors = json_post("/api/analyze", {"language": "cpp", "code": "int main() {\n    int value = 10\n    return value;\n}"})["diagnostics"]
    assert any(e["severity"] == "error" and e["line"] == 3 for e in errors), errors


def unicode_output():
    for language, code in [
        ("csharp", 'Console.WriteLine("أهلاً ✓");'),
        ("cpp", '#include <iostream>\nint main(){std::cout << "أهلاً ✓" << std::endl;}'),
    ]:
        output, _, exit = run(language, code)
        assert output.strip() == "أهلاً ✓" and exit["code"] == 0, (output, exit)


def interactive():
    for language, code in [
        ("csharp", 'Console.Write("Name: "); var name = Console.ReadLine(); Console.WriteLine($"Hello, {name}!");'),
        ("cpp", '#include <iostream>\n#include <string>\nint main(){std::string name;std::cout << "Name: ";std::getline(std::cin,name);std::cout << "Hello, " << name << "!" << std::endl;}'),
    ]:
        def send(run_id):
            post(f"/api/runs/{run_id}/input", {"text": "Ahmed", "close": True}).close()
        output, _, exit = run(language, code, on_running=send)
        assert "Hello, Ahmed!" in output and exit["code"] == 0, (output, exit)


def preset_and_eof():
    for language, code in [
        ("csharp", 'int sum = 0; string? line; while ((line = Console.ReadLine()) != null) sum += int.Parse(line); Console.WriteLine(sum);'),
        ("cpp", '#include <iostream>\nint main(){int sum=0,n;while(std::cin>>n)sum+=n;std::cout<<sum<<std::endl;}'),
    ]:
        output, _, exit = run(language, code, input="1\n2\n3", closeInput=True)
        assert output.strip() == "6" and exit["code"] == 0, (output, exit)


def runtime_error():
    _, errors, exit = run("csharp", 'throw new InvalidOperationException("test failure");')
    assert "test failure" in errors and exit["code"] != 0, (errors, exit)


def build_failure():
    _, _, exit = run("csharp", 'Console.WriteLine("broken")')
    assert exit["reason"] == "build-error", exit
    _, _, exit = run("cpp", "int main(){missing();}")
    assert exit["reason"] == "build-error", exit


def stop():
    def stop_run(run_id):
        post(f"/api/runs/{run_id}/stop", {}).close()
    _, _, exit = run("csharp", "while (true) { System.Threading.Thread.Sleep(100); }", on_running=stop_run)
    assert exit["reason"] == "stopped", exit


def timeout():
    _, _, exit = run("cpp", "int main(){while(true){}}", timeout=5)
    assert exit["reason"] == "timeout" and exit["elapsed"] < 10000, exit


def completions():
    items = json_post("/api/completions", {"code": "Console.", "offset": 8})
    assert any(i["label"] == "WriteLine" for i in items), items


def formatting():
    result = json_post("/api/format", {"code": 'class A{static void Main(){Console.WriteLine("{ hello }");}}', "offset": 0})
    assert '\n    static void Main()' in result["code"] and '"{ hello }"' in result["code"], result


for name, fn in [
    ("valid code diagnostics · C# / C++", valid_analysis),
    ("live error locations · C# / C++", diagnostics),
    ("real execution and Unicode · C# / C++", unicode_output),
    ("interactive stdin · C# / C++", interactive),
    ("preset input and EOF · C# / C++", preset_and_eof),
    ("runtime exception and stderr", runtime_error),
    ("build failure · C# / C++", build_failure),
    ("stop a running process", stop),
    ("execution timeout", timeout),
    ("semantic C# completion", completions),
    ("syntax-aware C# formatting", formatting),
]:
    check(name, fn)
print(f"\n{passed} integration checks passed.")
