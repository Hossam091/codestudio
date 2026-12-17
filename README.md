# CodeStudio

A local development environment for **C# and C++** in the browser, with a Visual Studio 2022 style shell.

## Run

Requirements: **.NET SDK 10** and **g++** with C++20 support.

```bash
git clone https://github.com/Hossam091/codestudio.git ~/CodeStudio && cd ~/CodeStudio && bash start.sh
```

Open **http://localhost:5050**. The app binds to the loopback interface only.

Screenshots are in `docs/screenshots/`.

## Features

- Visual Studio 2022 style shell: title bar, menu bar and toolbar, Solution Explorer, document tabs, an Output / Error List panel and a blue status bar.
- Start window: project name and location, then a C# or C++ console template, plus the last 10 projects.
- Real folders and files on disk, with a folder browser and recent projects.
- Local Monaco editor: syntax colouring, line numbers, suggestions, search, folding and shortcuts.
- C# analysis with Roslyn and C++ analysis with GCC while you type.
- Errors and warnings under the line and in the Error List; click an entry to jump to the position.
- Real builds and runs with streamed output, and a stop that ends the whole process tree.
- Run opens a console window with the output and the interactive input field. Enter closes it once the program has finished; Esc closes it at any time without stopping the program.
- Prepared or interactive input, with an EOF button to close stdin.
- Automatic save to disk, a browser copy for unsaved edits, and editor options.
- Code snippets, full screen mode, and a resizable output panel.
- Assets, fonts and the editor ship with the project; no internet connection is needed after setup.

**F5** or **Ctrl+Enter** runs the program, **Shift+F5** stops it.

Pick a name and an existing folder, press **Next**, then choose the language card to create the project and open the editor.
The folder button above the editor returns to the start window. **Open a project** opens a folder created by CodeStudio earlier.
If older code exists in the browser, an option copies it into the new project without clearing the old copy.
A project location is a folder on the machine that runs the server. An existing folder is never overwritten when a project is created.

## Checks

With the server running:

```bash
python3 tests/smoke.py
python3 tests/projects.py
```

The checks cover both languages, error positions, interactive and prepared input, EOF, run errors, stop, the run timeout and C# completion.

## Implementation

ASP.NET Core 10, JavaScript, Monaco Editor 0.52.2, Roslyn from the .NET SDK, and GCC.
Each project has one language: `Program.cs` with a `.csproj`, or `main.cpp` with a `CMakeLists.txt`, plus `.codestudio-project.json` for project metadata.
The editor runs the main code file in a separate temporary folder per run, removed when it ends.
The code limit is 100,000 characters and the output limit 256 KB. The build timeout is 20 seconds and the run timeout is 10 to 120 seconds, from the options.
The app is meant for trusted local use; any public deployment needs isolated containers for code execution.

The Monaco license is in `wwwroot/vendor/monaco/LICENSE`. The bundled fonts are Inter and JetBrains Mono, both under the SIL Open Font License.
