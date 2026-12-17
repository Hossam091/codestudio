(() => {
    'use strict';
    const $ = id => document.getElementById(id);
    const icon = name => `<svg class="icon" aria-hidden="true"><use href="#i-${name}"/></svg>`;
    const escape = value => String(value).replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
    const filenames = { csharp: 'Program.cs', cpp: 'main.cpp' };
    const defaults = {
        csharp: `using System;
using System.Collections.Generic;
using System.Linq;
using System.Text.RegularExpressions;

namespace HelloWorld
{
    public class Program
    {
        public static void Main(string[] args)
        {

        }
    }
}
`,
        cpp: `#include <iostream>

using namespace std;

int main()
{

    return 0;
}
`
    };
    const examples = {
        hello: {
            title: 'Hello, World', description: 'Your first program: print a message and get going.', icon: 'code',
            csharp: 'using System;\n\nConsole.WriteLine("Hello, World! 🚀");\nConsole.WriteLine("Welcome to CodeStudio!");\n',
            cpp: '#include <iostream>\nusing namespace std;\n\nint main()\n{\n    cout << "Hello, World! 🚀" << endl;\n    cout << "Welcome to CodeStudio!" << endl;\n    return 0;\n}\n'
        },
        input: {
            title: 'Getting to know you', description: 'Try interactive input with your name and age.', icon: 'terminal',
            csharp: 'using System;\n\nConsole.Write("What is your name? ");\nstring name = Console.ReadLine() ?? "Friend";\n\nConsole.Write("How old are you? ");\nif (int.TryParse(Console.ReadLine(), out int age))\n{\n    Console.WriteLine($"Hello, {name}! Next year you will be {age + 1}.");\n}\nelse\n{\n    Console.WriteLine("Please enter a valid number for your age.");\n}\n',
            cpp: '#include <iostream>\n#include <string>\nusing namespace std;\n\nint main()\n{\n    string name;\n    int age;\n\n    cout << "What is your name? ";\n    getline(cin, name);\n\n    cout << "How old are you? ";\n    if (cin >> age)\n        cout << "Hello, " << name << "! Next year you will be " << age + 1 << "." << endl;\n    else\n        cout << "Please enter a valid number for your age." << endl;\n\n    return 0;\n}\n'
        },
        sum: {
            title: 'Number crunching', description: 'Read a list of numbers and print their sum and average.', icon: 'sparkles',
            csharp: 'using System;\n\nConsole.Write("How many numbers? ");\nif (!int.TryParse(Console.ReadLine(), out int count) || count < 1)\n{\n    Console.WriteLine("Please enter a positive count.");\n    return;\n}\n\ndouble sum = 0;\nfor (int i = 0; i < count; i++)\n{\n    Console.Write($"Number {i + 1}: ");\n    if (double.TryParse(Console.ReadLine(), out double number))\n        sum += number;\n}\n\nConsole.WriteLine($"\\nSum = {sum} | Average = {sum / count:F2}");\n',
            cpp: '#include <iostream>\n#include <iomanip>\nusing namespace std;\n\nint main()\n{\n    int count;\n    cout << "How many numbers? ";\n    if (!(cin >> count) || count < 1)\n    {\n        cout << "Please enter a positive count." << endl;\n        return 0;\n    }\n\n    double sum = 0, number;\n    for (int i = 0; i < count; i++)\n    {\n        cout << "Number " << i + 1 << ": ";\n        if (cin >> number) sum += number;\n    }\n\n    cout << "\\nSum = " << sum << " | Average = "\n         << fixed << setprecision(2) << sum / count << endl;\n    return 0;\n}\n'
        }
    };

    const storage = {
        get(key, fallback) { try { return JSON.parse(localStorage.getItem('codestudio.' + key)) ?? fallback; } catch { return fallback; } },
        set(key, value) { try { localStorage.setItem('codestudio.' + key, JSON.stringify(value)); return true; } catch { return false; } }
    };
    const settings = { fontSize: 13, minimap: true, wordWrap: false, timeout: 60, ...storage.get('settings', {}) };
    let language = storage.get('language', 'csharp');
    if (!filenames[language]) language = 'csharp';
    let editor;
    let activePanel = 'output';
    let analyzeTimer, saveTimer, toastTimer, connectionTimer;
    let analysisController;
    let runController;
    let running = false;
    let runId = null;
    let stdinClosed = false;
    let receivedExit = false;
    let runLanguage;
    let runVersion;
    let runInput = '';
    let runCloseInput = false;
    let currentOutput;
    let panelExpanded = false;
    let savedPanelHeight = '';
    const models = {};
    const views = {};
    const diagnostics = { csharp: [], cpp: [] };
    const inputData = storage.get('inputs', { csharp: '', cpp: '' });
    let currentProject = null;
    let pendingProject = null;
    let replaceModelContent = false;
    let modelDirty = false;
    let saveQueue = Promise.resolve();
    let saveRevision = 0;
    let pickerMode = 'location';
    let activeBrowsePath = '';
    let projectBusy = false;
    const previousFiles = storage.get('files', {});

    async function api(path, options = {}) {
        const response = await fetch(path, options);
        const result = await response.json().catch(() => ({}));
        if (!response.ok) throw new Error(result.error || 'The request could not be completed.');
        return result;
    }

    function toast(message) {
        $('toast').textContent = message;
        $('toast').classList.add('show');
        clearTimeout(toastTimer);
        toastTimer = setTimeout(() => $('toast').classList.remove('show'), 3300);
    }

    function showDialog(title, body, eyebrow = 'CodeStudio') {
        $('dialogTitle').textContent = title;
        $('dialogEyebrow').textContent = eyebrow;
        $('dialogBody').innerHTML = body;
        if (!$('appDialog').open) $('appDialog').showModal();
    }
    $('closeDialog').onclick = () => $('appDialog').close();
    $('appDialog').addEventListener('click', e => {
        if (e.target === $('appDialog')) {
            const rect = $('appDialog').getBoundingClientRect();
            if (e.clientX < rect.left || e.clientX > rect.right || e.clientY < rect.top || e.clientY > rect.bottom) $('appDialog').close();
        }
    });

    function setWizardStep(step) {
        const chooseLanguage = step === 'language';
        $('detailsStep').classList.toggle('hidden', chooseLanguage);
        $('languageStep').classList.toggle('hidden', !chooseLanguage);
        $('projectCounter').textContent = chooseLanguage ? '02' : '01';
        $('progressFill').style.width = chooseLanguage ? '100%' : '50%';
        $('startPanelTitle').textContent = chooseLanguage ? 'Choose a template' : 'New Project';
        window.scrollTo(0, 0);
    }

    function showStartScreen() {
        clearTimeout(analyzeTimer);
        analysisController?.abort();
        runController?.abort();
        runController = null;
        setRunning(false);
        $('startScreen').classList.remove('hidden');
        $('ideShell').classList.add('hidden');
        $('statusBar').classList.add('hidden');
        closeOutputWindow();
        document.body.classList.remove('focus-mode', 'sidebar-hidden');
        setWizardStep('details');
        renderRecentProjects();
        document.title = 'CodeStudio';
    }

    function showIdeScreen() {
        $('startScreen').classList.add('hidden');
        $('ideShell').classList.remove('hidden');
        $('statusBar').classList.remove('hidden');
        document.body.classList.remove('focus-mode');
        window.scrollTo(0, 0);
        requestAnimationFrame(() => { editor?.layout(); editor?.focus(); });
    }

    function setFormError(message) {
        $('projectFormError').textContent = message;
        $('projectFormError').classList.toggle('hidden', !message);
    }

    function renderRecentProjects() {
        let projects = storage.get('recentProjects', []);
        if (!Array.isArray(projects)) projects = [];
        $('recentProjects').innerHTML = projects.length ? projects.slice(0, 10).map(project => {
            const language = project.language === 'cpp' ? 'cpp' : 'csharp';
            const languageLabel = language === 'cpp' ? 'C++' : 'C#';
            return `<button type="button" class="recent-project" data-recent-path="${escape(project.path)}"><span class="recent-project-icon ${language}">${languageLabel}</span><span class="recent-project-info"><strong>${escape(project.name)}</strong><small>${escape(project.path)}</small></span><span class="recent-project-meta">${languageLabel}<svg class="icon"><use href="#i-chevron"/></svg></span></button>`;
        }).join('') : '<div class="recent-empty"><span class="recent-empty-icon"><svg class="icon"><use href="#i-clock"/></svg></span><span><strong>Recent projects</strong><small>Projects you open appear here.</small></span></div>';
    }

    function addRecentProject(project) {
        const projects = storage.get('recentProjects', []).filter(item => item.id !== project.id && item.path !== project.path);
        projects.unshift({ id: project.id, name: project.name, language: project.language, path: project.path, updatedAt: new Date().toISOString() });
        storage.set('recentProjects', projects.slice(0, 10));
    }

    async function loadLocationOptions() {
        try {
            const result = await api('/api/projects/locations');
            const field = $('projectLocationInput');
            if (!field.value) field.value = result.defaultPath;
            $('locationHint').textContent = 'A new folder with the project name will be created in this location.';
            return result.locations;
        } catch (error) {
            $('locationHint').textContent = 'Start the server to browse folders on this machine.';
            setFormError(error.message);
            return [];
        }
    }

    $('projectDetailsForm').addEventListener('submit', async event => {
        event.preventDefault();
        const name = $('projectNameInput').value.trim();
        const location = $('projectLocationInput').value.trim();
        if (!name) { setFormError('Enter a project name first.'); $('projectNameInput').focus(); return; }
        if (name.length > 80 || name === '.' || name === '..' || /[<>:"/\\|?*\u0000-\u001f]/.test(name) || /[. ]$/.test(name)) {
            setFormError('That name is not valid for a folder. Remove special characters or use a shorter name.'); $('projectNameInput').focus(); return;
        }
        if (!location) { setFormError('Choose where to save the project.'); $('browseLocationButton').focus(); return; }
        const button = event.submitter || $('projectDetailsForm').querySelector('[type="submit"]');
        button.disabled = true;
        button.querySelector('span').textContent = 'Checking the location...';
        setFormError('');
        try {
            const directory = await api('/api/projects/browse?path=' + encodeURIComponent(location));
            $('projectNameInput').value = name;
            $('projectLocationInput').value = directory.currentPath;
            $('languageStepProjectName').textContent = name;
            $('summaryName').textContent = name;
            $('summaryLocation').textContent = directory.currentPath + '/' + name;
            $('languageCreateError').classList.add('hidden');
            setWizardStep('language');
            document.querySelector('[data-template]').focus();
        } catch (error) {
            setFormError(error.message);
        } finally {
            button.disabled = false;
            button.querySelector('span').textContent = 'Next: choose a template';
        }
    });

    $('projectNameInput').addEventListener('input', () => {
        setFormError('');
        if (!$('languageStep').classList.contains('hidden')) $('languageStepProjectName').textContent = $('projectNameInput').value.trim() || 'Your project';
    });
    $('projectLocationInput').addEventListener('input', () => setFormError(''));
    $('backToDetails').onclick = () => setWizardStep('details');
    async function leaveProject() {
        if (projectBusy) return;
        clearTimeout(saveTimer);
        if (currentProject) await save();
        currentProject = null;
        showStartScreen();
    }
    $('projectsButton').onclick = leaveProject;
    document.querySelector('#ideShell .brand').onclick = event => { event.preventDefault(); leaveProject(); };
    $('openProjectButton').onclick = () => openFolderPicker('open');
    $('browseLocationButton').onclick = () => openFolderPicker('location');
    $('recentProjects').addEventListener('click', event => {
        const button = event.target.closest('[data-recent-path]');
        if (button) openProjectPath(button.dataset.recentPath);
    });

    async function openFolderPicker(mode) {
        pickerMode = mode;
        let locations = [];
        try { const result = await api('/api/projects/locations'); locations = result.locations; }
        catch (error) { toast(error.message); return; }
        const inputLocation = $('projectLocationInput').value.trim();
        const seed = mode === 'location' && inputLocation ? inputLocation : locations[0]?.path || '';
        const isOpen = mode === 'open';
        activeBrowsePath = '';
        let browseRevision = 0;
        showDialog(isOpen ? 'Open Project' : 'Choose Location', `<p class="dialog-description">${isOpen ? 'Browse to the project folder, then choose Open Project.' : 'Choose an existing folder on this machine. The project folder is created inside it.'}</p><div class="folder-browser"><div class="browser-path-row"><input id="browserPathInput" dir="ltr" autocomplete="off" aria-label="Folder path"><button class="browser-go-button" id="browserGoButton">Go</button></div><div class="browser-quick-locations" id="browserQuickLocations"></div><div class="browser-current"><svg class="icon"><use href="#i-folder"/></svg><span id="browserCurrentPath" dir="ltr"></span><button class="browser-parent" id="browserParent">Up</button></div><div class="browser-error hidden" id="browserError" role="alert"></div><div class="browser-list" id="browserList"><div class="browser-empty">Opening folder...</div></div><div class="browser-footer"><span class="browser-mode-note" id="browserModeNote"></span><button class="browser-select-current" id="browserSelectCurrent">${isOpen ? 'Open Project' : 'Select Folder'}</button></div></div>`, 'Projects');
        $('browserModeNote').textContent = isOpen ? 'Choose a folder that contains a CodeStudio project.' : 'A new project folder is created in the selected location.';
        $('browserQuickLocations').innerHTML = locations.map(location => `<button type="button" data-quick-path="${escape(location.path)}" title="${escape(location.path)}">${escape(location.label)}</button>`).join('');
        $('browserQuickLocations').onclick = event => {
            const button = event.target.closest('[data-quick-path]');
            if (button) browseTo(button.dataset.quickPath);
        };
        $('browserList').onclick = event => {
            const button = event.target.closest('[data-directory-path]');
            if (button) browseTo(button.dataset.directoryPath);
        };
        $('browserGoButton').onclick = () => browseTo($('browserPathInput').value.trim());
        $('browserPathInput').onkeydown = event => { if (event.key === 'Enter') { event.preventDefault(); browseTo($('browserPathInput').value.trim()); } };
        $('browserParent').onclick = () => { const parent = $('browserParent').dataset.parent; if (parent) browseTo(parent); };
        $('browserSelectCurrent').onclick = async () => {
            if (!activeBrowsePath) return;
            if (pickerMode === 'location') {
                $('appDialog').close();
                $('projectLocationInput').value = activeBrowsePath;
                $('locationHint').textContent = 'A new folder named "' + ($('projectNameInput').value.trim() || 'Project') + '" will be created in this location.';
                setFormError('');
            } else await openProjectPath(activeBrowsePath);
        };
        await browseTo(seed);

        async function browseTo(path) {
            const revision = ++browseRevision;
            activeBrowsePath = '';
            $('browserSelectCurrent').disabled = true;
            $('browserError').classList.add('hidden');
            $('browserList').innerHTML = '<div class="browser-empty"><span class="loader"></span></div>';
            try {
                const directory = await api('/api/projects/browse?path=' + encodeURIComponent(path));
                if (revision !== browseRevision || !$('browserList') || !$('appDialog').open) return;
                activeBrowsePath = directory.currentPath;
                $('browserSelectCurrent').disabled = false;
                $('browserPathInput').value = directory.currentPath;
                $('browserCurrentPath').textContent = directory.currentPath;
                $('browserParent').dataset.parent = directory.parentPath || '';
                $('browserParent').disabled = !directory.parentPath;
                $('browserParent').style.opacity = directory.parentPath ? '1' : '.4';
                $('browserList').innerHTML = directory.directories.length ? directory.directories.map(entry => `<button type="button" class="browser-directory" data-directory-path="${escape(entry.path)}"><svg class="icon"><use href="#i-folder"/></svg><span>${escape(entry.name)}</span><svg class="icon browser-directory-open"><use href="#i-chevron"/></svg></button>`).join('') : '<div class="browser-empty">No folders here. Select this folder or enter another path.</div>';
            } catch (error) {
                if (revision !== browseRevision || !$('browserList') || !$('appDialog').open) return;
                $('browserList').innerHTML = '<div class="browser-empty">This folder could not be shown.</div>';
                $('browserError').textContent = error.message;
                $('browserError').classList.remove('hidden');
            }
        }
    }

    function setProjectBusy(value) {
        projectBusy = value;
        document.querySelectorAll('[data-template], [data-recent-path], #openProjectButton, #backToDetails, #browserSelectCurrent').forEach(button => button.disabled = value);
    }

    // The code a brand new project starts from. A previous-session buffer only counts when it
    // really holds code, so an empty or whitespace-only leftover can never blank a new project.
    function startingCode(language) {
        const previous = previousFiles[language];
        const usePrevious = $('usePreviousCode').checked && hasCode(previous);
        return usePrevious ? previous : defaults[language];
    }
    function hasCode(value) { return typeof value === 'string' && value.trim().length > 0; }

    async function createProject(language) {
        if (projectBusy) return;
        const buttons = [...document.querySelectorAll('[data-template]')];
        setProjectBusy(true);
        $('languageCreateError').classList.add('hidden');
        const sourceName = language === 'csharp' ? 'C#' : 'C++';
        buttons.find(button => button.dataset.template === language).querySelector('.language-card-action').innerHTML = `Creating ${sourceName}... <span class="loader" aria-hidden="true"></span>`;
        try {
            const project = await api('/api/projects/create', {
                method: 'POST', headers: { 'Content-Type': 'application/json' },
                body: JSON.stringify({ name: $('projectNameInput').value.trim(), location: $('projectLocationInput').value.trim(), language,
                    code: startingCode(language) })
            });
            await activateProject(project, { fresh: true });
        } catch (error) {
            $('languageCreateError').textContent = error.message;
            $('languageCreateError').classList.remove('hidden');
        } finally {
            setProjectBusy(false);
            buttons.find(button => button.dataset.template === 'csharp').querySelector('.language-card-action').innerHTML = `Start with C# <svg class="icon"><use href="#i-chevron"/></svg>`;
            buttons.find(button => button.dataset.template === 'cpp').querySelector('.language-card-action').innerHTML = `Start with C++ <svg class="icon"><use href="#i-chevron"/></svg>`;
        }
    }
    document.querySelectorAll('[data-template]').forEach(button => button.onclick = () => createProject(button.dataset.template));

    async function openProjectPath(path) {
        if (projectBusy) return;
        setProjectBusy(true);
        try {
            const project = await api('/api/projects/open', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ path }) });
            $('appDialog').close();
            await activateProject(project);
        } catch (error) {
            if ($('appDialog').open) {
                const note = $('browserError');
                if (note) { note.textContent = error.message; note.classList.remove('hidden'); }
            } else { setFormError(error.message); toast(error.message); }
        } finally {
            setProjectBusy(false);
        }
    }

    async function activateProject(project, options = {}) {
        if (!editor) {
            pendingProject = { project, options };
            addRecentProject(project);
            $('runButton').disabled = true;
            showIdeScreen();
            return;
        }
        clearTimeout(saveTimer);
        clearTimeout(analyzeTimer);
        analysisController?.abort();
        currentProject = project;
        runInput = '';
        const cached = storage.get('project.' + project.id, {});
        const recoverDraft = cached.dirty && hasCode(cached.code) && cached.code !== project.code;
        // A new project always opens with the template of its language, whatever the
        // browser or the response left behind. An existing project keeps its own code.
        const wanted = recoverDraft ? cached.code : project.code;
        const content = hasCode(wanted) || (!options.fresh && typeof wanted === 'string') ? wanted : defaults[project.language];
        const wroteTemplate = content !== project.code;
        if (wroteTemplate) currentProject = project = { ...project, code: content };
        replaceModelContent = true;
        models[project.language].setValue(content);
        replaceModelContent = false;
        modelDirty = recoverDraft || wroteTemplate;
        switchLanguage(project.language);
        delete views[language];
        editor.setPosition({ lineNumber: 1, column: 1 });
        editor.setScrollTop(0);
        inputData[language] = cached.input || '';
        $('stdinEditor').value = inputData[language];
        storage.set('inputs', inputData);
        updateInputDot();
        $('projectTitle').textContent = project.name;
        $('projectTitle').title = project.path;
        $('explorerProjectName').textContent = project.name;
        $('breadcrumbProject').textContent = project.name;
        $('filename').textContent = project.fileName;
        $('fileTotal').textContent = '2';
        $('projectConfigFile').textContent = language === 'csharp' ? project.name + '.csproj' : 'CMakeLists.txt';
        $('projectConfigFile').title = $('projectConfigFile').textContent;
        $('projectDiskPath').textContent = project.path;
        $('projectDiskPath').title = project.path;
        document.title = project.name + ' - CodeStudio';
        document.querySelectorAll('.tree-file,.editor-tab[data-language]').forEach(button => {
            const visible = button.dataset.language === language;
            button.classList.toggle('hidden', !visible);
        });
        $('languageSelect').disabled = true;
        $('languageSelect').title = 'This project language';
        $('languageSelect').closest('.language-select').style.pointerEvents = 'none';
        $('runButton').disabled = false;
        diagnostics[language] = [];
        setDiagnostics(language, []);
        clearTerminal();
        showPanel('output');
        $('interactiveInput').value = '';
        addRecentProject(project);
        showIdeScreen();
        $('saveStatus').innerHTML = icon('cloud') + '<span>Project saved to disk</span>';
        scheduleAnalyze(80);
        cacheDraft();
        if (recoverDraft) toast('Your latest edits were restored from the browser copy.');
        if (recoverDraft || wroteTemplate) save();
    }

    function cacheDraft() {
        if (!currentProject || !models[currentProject.language]) return;
        const code = models[currentProject.language].getValue();
        return storage.set('project.' + currentProject.id, {
            path: currentProject.path, name: currentProject.name, language: currentProject.language,
            input: $('stdinEditor').value, code, dirty: code !== currentProject.code
        });
    }

    function save() {
        if (!currentProject || !models[currentProject.language]) return Promise.resolve();
        clearTimeout(saveTimer);
        const project = { ...currentProject };
        const code = models[project.language].getValue();
        // Nothing is written until the buffer actually differs from what the project opened
        // with, so a freshly opened project can never be overwritten by a stale buffer.
        if (!modelDirty && code === project.code) return Promise.resolve({ saved: false, unchanged: true });
        const revision = ++saveRevision;
        cacheDraft();
        storage.set('recentProjects', storage.get('recentProjects', []).map(item => item.id === project.id ? { ...item, updatedAt: new Date().toISOString() } : item));
        $('saveStatus').innerHTML = icon('cloud') + '<span>Saving changes...</span>';
        saveQueue = saveQueue.catch(() => {}).then(async () => {
            const response = await fetch('/api/projects/save', {
                method: 'POST', headers: { 'Content-Type': 'application/json' },
                body: JSON.stringify({ path: project.path, id: project.id, code })
            });
            const result = await response.json().catch(() => ({}));
            if (!response.ok) throw new Error(result.error || 'Could not save the project to disk.');
            const cached = storage.get('project.' + project.id, {});
            if (cached.code === code) storage.set('project.' + project.id, { ...cached, dirty: false });
            if (currentProject?.id === project.id) {
                currentProject.code = code;
                modelDirty = models[project.language].getValue() !== code;
            }
            if (revision === saveRevision && currentProject?.id === project.id)
                $('saveStatus').innerHTML = icon('cloud') + '<span>All changes saved</span>';
            return result;
        }).catch(error => {
            if (revision === saveRevision && currentProject?.id === project.id)
                $('saveStatus').innerHTML = icon('warning') + `<span>${escape(error.message)}</span>`;
            return null;
        });
        return saveQueue;
    }

    async function saveWithFeedback() {
        if (!currentProject) return;
        const result = await save();
        if (result?.unchanged) toast('No changes to save.');
        else toast(result ? 'Project saved to disk.' : 'Could not save to disk. A copy was kept in the browser when storage is available.');
    }

    function updateCursor() {
        const p = editor?.getPosition();
        if (p) $('cursorPosition').textContent = `Ln ${p.lineNumber}, Col ${p.column}`;
    }

    function switchLanguage(next) {
        if (!models[next] || currentProject && currentProject.language !== next) return;
        if (editor.getModel()) views[language] = editor.saveViewState();
        inputData[language] = $('stdinEditor').value;
        language = next;
        editor.setModel(models[language]);
        editor.updateOptions({ ariaLabel: 'Code editor ' + filenames[language] });
        if (views[language]) editor.restoreViewState(views[language]);
        storage.set('language', language);
        $('languageSelect').value = language;
        $('filename').textContent = filenames[language];
        $('breadcrumbIcon').textContent = language === 'csharp' ? 'C#' : 'C++';
        $('breadcrumbIcon').className = 'file-icon ' + (language === 'csharp' ? 'cs' : 'cpp');
        $('statusLanguage').textContent = language === 'csharp' ? 'C#' : 'C++';
        $('stdinEditor').value = inputData[language] || '';
        updateInputDot();
        document.querySelectorAll('[data-language]').forEach(button => {
            const active = button.dataset.language === language;
            button.classList.toggle(button.classList.contains('tree-file') ? 'selected' : 'active', active);
            button.setAttribute('aria-selected', String(active));
        });
        renderProblems();
        updateCursor();
        scheduleAnalyze(100);
    }

    function scheduleAnalyze(delay = 650) {
        clearTimeout(analyzeTimer);
        analysisController?.abort();
        if (!currentProject) return;
        $('analysisStatus').textContent = 'Analyzing...';
        analyzeTimer = setTimeout(analyze, delay);
    }

    async function analyze() {
        const lang = language;
        const model = models[lang];
        const version = model.getVersionId();
        const controller = new AbortController();
        analysisController = controller;
        try {
            const response = await fetch('/api/analyze', {
                method: 'POST', headers: { 'Content-Type': 'application/json' },
                body: JSON.stringify({ language: lang, code: model.getValue() }), signal: controller.signal
            });
            if (!response.ok) throw new Error('analysis');
            const result = await response.json();
            if (version !== model.getVersionId() || controller.signal.aborted) return;
            setDiagnostics(lang, result.diagnostics);
            setConnected(true);
        } catch (e) {
            if (e.name !== 'AbortError') {
                $('analysisStatus').textContent = 'Analysis unavailable - check the server connection';
                setConnected(false);
            }
        }
    }

    function setDiagnostics(lang, items) {
        diagnostics[lang] = items;
        monaco.editor.setModelMarkers(models[lang], 'compiler', items.map(d => ({
            severity: d.severity === 'error' ? monaco.MarkerSeverity.Error : monaco.MarkerSeverity.Warning,
            message: d.message, code: d.code, source: lang === 'csharp' ? 'C#' : 'GCC',
            startLineNumber: d.line, startColumn: d.column,
            endLineNumber: d.endLine, endColumn: d.endColumn
        })));
        if (lang === language) renderProblems();
    }

    function renderProblems() {
        const items = diagnostics[language];
        const errors = items.filter(d => d.severity === 'error').length;
        const warnings = items.length - errors;
        $('errorCount').textContent = errors;
        $('warningCount').textContent = warnings;
        $('problemCount').textContent = items.length;
        $('problemCount').classList.toggle('has-errors', errors > 0);
        $('analysisStatus').textContent = errors ? `${errors} ${errors === 1 ? 'error' : 'errors'}` : warnings ? `${warnings} ${warnings === 1 ? 'warning' : 'warnings'}` : 'Ready';
        if (!items.length) {
            $('problemsList').innerHTML = `<div class="problems-empty">${icon('check')}<div><strong>No issues found</strong><p>The current file has no errors or warnings.</p></div></div>`;
            return;
        }
        $('problemsList').innerHTML = items.map((d, i) => `<button class="problem-row ${d.severity}" data-problem="${i}">${icon(d.severity === 'error' ? 'error' : 'warning')}<span class="problem-code">${escape(d.code)}</span><span class="problem-message">${escape(d.message)}</span><span class="problem-position">${escape(filenames[language])}:${d.line}:${d.column}</span></button>`).join('');
    }
    $('problemsList').addEventListener('click', e => {
        const button = e.target.closest('[data-problem]');
        if (!button) return;
        const d = diagnostics[language][button.dataset.problem];
        editor.setPosition({ lineNumber: d.line, column: d.column });
        editor.revealLineInCenter(d.line);
        editor.focus();
    });

    function showPanel(name) {
        activePanel = name;
        document.querySelectorAll('[data-panel]').forEach(b => {
            b.classList.toggle('active', b.dataset.panel === name);
            b.setAttribute('aria-selected', String(b.dataset.panel === name));
        });
        ['output', 'input', 'problems'].forEach(p => $('panel-' + p).classList.toggle('hidden', p !== name));
        if (name === 'output') scrollTerminal();
    }

    function scrollTerminal() { requestAnimationFrame(() => { $('terminalContent').scrollTop = $('terminalContent').scrollHeight; }); }

    function clearTerminal() {
        $('terminalLines').replaceChildren();
        $('terminalWelcome').classList.remove('hidden');
        $('executionTime').classList.add('hidden');
        currentOutput = null;
    }

    function appendLog(message, type = 'info') {
        $('terminalWelcome').classList.add('hidden');
        currentOutput = null;
        const row = document.createElement('div');
        row.className = 'terminal-log ' + type;
        const time = new Date().toLocaleTimeString('en-GB', { hour12: false });
        row.innerHTML = icon(type === 'success' ? 'check' : type === 'error' ? 'error' : 'terminal') + `<span>${escape(message)}</span><span class="log-time">${time}</span>`;
        $('terminalLines').append(row);
        scrollTerminal();
    }

    function appendOutput(text, type) {
        $('terminalWelcome').classList.add('hidden');
        if (!currentOutput || currentOutput.dataset.type !== type) {
            currentOutput = document.createElement('div');
            currentOutput.className = 'program-output ' + type;
            currentOutput.dataset.type = type;
            $('terminalLines').append(currentOutput);
        }
        currentOutput.append(document.createTextNode(text));
        scrollTerminal();
    }

    function setInputEnabled(enabled) {
        $('interactiveInput').disabled = !enabled;
        $('sendInput').disabled = !enabled;
        $('eofButton').disabled = !enabled;
        $('interactiveInput').placeholder = enabled ? 'Type program input, press Enter to send...' : stdinClosed && running ? 'End of input (EOF) sent' : 'Interactive input - run the program to start';
    }

    let outputWindowOpen = false;

    function updateOutputWindowState() {
        const state = $('outputWindowState');
        const hint = $('outputWindowHint');
        if (!state || !hint) return;
        state.textContent = running ? 'Running' : 'Finished';
        state.classList.toggle('running', running);
        hint.textContent = running
            ? 'Enter in the input sends a line to the program - Esc closes this window only'
            : 'Press Enter to close - Esc closes it at any time';
    }

    function openOutputWindow() {
        $('outputWindowFile').textContent = filenames[language];
        if (!outputWindowOpen) {
            outputWindowOpen = true;
            $('outputWindowBody').append($('terminalContent'));
            $('outputWindowFoot').append($('terminalForm'));
            $('outputWindow').classList.remove('hidden');
            $('outputWindowNote').classList.remove('hidden');
        }
        updateOutputWindowState();
        if (running && !$('interactiveInput').disabled) $('interactiveInput').focus();
        else $('outputWindowBody').focus();
    }

    function closeOutputWindow() {
        if (!outputWindowOpen) return;
        outputWindowOpen = false;
        $('outputWindow').classList.add('hidden');
        $('outputWindowNote').classList.add('hidden');
        $('panel-output').append($('terminalContent'));
        $('panel-output').append($('terminalForm'));
    }

    $('outputWindowClose').onclick = () => { closeOutputWindow(); editor?.focus(); };
    $('outputWindow').addEventListener('keydown', event => {
        if (event.key === 'Escape') { event.preventDefault(); closeOutputWindow(); editor?.focus(); return; }
        if (event.key !== 'Enter') return;
        if (running && event.target === $('interactiveInput')) return;
        if (running) return;
        event.preventDefault();
        closeOutputWindow();
        editor?.focus();
    });

    function setRunning(value) {
        running = value;
        $('runButton').disabled = value;
        $('runButton').classList.toggle('running', value);
        $('runLabel').textContent = value ? 'Building...' : 'Start';
        $('stopButton').classList.toggle('hidden', !value);
        if (!value) { runId = null; setInputEnabled(false); }
        updateOutputWindowState();
    }

    function onRunEvent(event) {
        const data = event.data;
        switch (event.type) {
            case 'started': runId = data.id; break;
            case 'status':
                appendLog(data.message, data.phase === 'running' ? 'success' : 'info');
                if (data.phase === 'running') {
                    $('runLabel').textContent = 'Running';
                    const hasInput = !!runInput.length;
                    stdinClosed = hasInput && runCloseInput;
                    setInputEnabled(!stdinClosed);
                    if (hasInput) appendOutput(runInput + '\n', 'stdin');
                }
                break;
            case 'stdout': case 'stderr': appendOutput(data.text, event.type); break;
            case 'diagnostics':
                if (models[runLanguage].getVersionId() === runVersion) setDiagnostics(runLanguage, data);
                data.filter(d => d.severity === 'error').forEach(d => appendOutput(`${filenames[runLanguage]}:${d.line}:${d.column} ${d.code}: ${d.message}\n`, 'stderr'));
                break;
            case 'error': appendLog(data.message, 'error'); break;
            case 'exit': {
                receivedExit = true;
                const time = data.elapsed < 1000 ? `${data.elapsed} ms` : `${(data.elapsed / 1000).toFixed(2)} s`;
                const messages = {
                    'build-error': '========== Build: 0 succeeded, 1 failed, 0 up-to-date, 0 skipped ==========\nBuild FAILED. See the Error List for details.',
                    'stopped': 'The program was stopped by the user.',
                    'timeout': 'The program exceeded the time limit and was stopped.',
                    'disconnected': 'The program stopped because the connection was lost.',
                    'error': 'The program ended with an error.'
                };
                const success = data.reason === 'completed' && data.code === 0;
                const exitCode = Number.isFinite(data.code) ? data.code : -1;
                const exitLine = `The program '[${runId || 'local'}] ${filenames[runLanguage] || 'program'}' has exited with code ${exitCode} (0x${(exitCode >>> 0).toString(16)}).`;
                appendLog(success ? `========== Build: 1 succeeded, 0 failed, 0 up-to-date, 0 skipped ==========\n${exitLine}` : (messages[data.reason] || exitLine), success ? 'success' : 'error');
                $('executionTime').classList.remove('hidden');
                $('executionTime').querySelector('span').textContent = time;
                setRunning(false);
                updateOutputWindowState();
                if (outputWindowOpen) $('outputWindowBody').focus();
                break;
            }
        }
    }

    async function run() {
        if (!editor || running || !currentProject || $('ideShell').classList.contains('hidden')) return;
        save();
        inputData[language] = $('stdinEditor').value;
        storage.set('inputs', inputData);
        runLanguage = language;
        runVersion = models[language].getVersionId();
        runInput = inputData[language] || '';
        runCloseInput = !!runInput.length && $('closeStdin').checked;
        receivedExit = false;
        stdinClosed = false;
        clearTerminal();
        showPanel('output');
        setRunning(true);
        appendLog(`------ Build started: Project: ${currentProject.name}, Configuration: Debug ------`, 'info');
        openOutputWindow();
        runController = new AbortController();
        const controller = runController;
        try {
            const response = await fetch('/api/run', {
                method: 'POST', headers: { 'Content-Type': 'application/json' }, signal: controller.signal,
                body: JSON.stringify({
                    language, code: models[language].getValue(), input: runInput,
                    closeInput: runCloseInput, timeout: Number(settings.timeout)
                })
            });
            if (!response.ok) {
                const result = await response.json().catch(() => ({}));
                throw new Error(result.error || 'Could not reach the run server.');
            }
            setConnected(true);
            const reader = response.body.getReader();
            const decoder = new TextDecoder();
            let buffer = '';
            while (true) {
                const { value, done } = await reader.read();
                buffer += decoder.decode(value || new Uint8Array(), { stream: !done });
                const messages = buffer.split('\n\n');
                buffer = messages.pop();
                for (const message of messages) {
                    if (runController === controller && !controller.signal.aborted && message.startsWith('data: ')) onRunEvent(JSON.parse(message.slice(6)));
                }
                if (done) break;
            }
            if (!receivedExit && !controller.signal.aborted) appendLog('The connection was lost before the run completed. Try again.', 'error');
        } catch (e) {
            if (e.name !== 'AbortError') {
                appendLog(e.message || 'Could not start the program. Check the server connection.', 'error');
                setConnected(false);
            }
        } finally {
            if (runController === controller) {
                setRunning(false);
                runController = null;
            }
        }
    }

    async function stop() {
        if (!running) return;
        if (!runId) {
            runController?.abort();
            appendLog('Run stopped.', 'error');
            setRunning(false);
            return;
        }
        try {
            const response = await fetch(`/api/runs/${runId}/stop`, { method: 'POST' });
            if (!response.ok && response.status !== 404) throw new Error();
        } catch {
            runController?.abort();
            appendLog('The run connection was closed.', 'error');
            setRunning(false);
        }
    }

    async function sendInput(close = false) {
        if (!runId || !running || stdinClosed) return;
        const text = close ? '' : $('interactiveInput').value;
        try {
            const response = await fetch(`/api/runs/${runId}/input`, {
                method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ text: close ? '' : text + '\n', close })
            });
            if (!response.ok) throw new Error();
            if (close) {
                stdinClosed = true;
                setInputEnabled(false);
                appendLog('End of input (EOF) sent.');
            } else {
                appendOutput(text + '\n', 'stdin');
                $('interactiveInput').value = '';
                $('interactiveInput').focus();
            }
        } catch { toast('The program has ended or no longer accepts input.'); }
    }

    function updateInputDot() { $('inputDot').classList.toggle('hidden', !$('stdinEditor').value.length); }
    $('stdinEditor').addEventListener('input', () => {
        inputData[language] = $('stdinEditor').value;
        storage.set('inputs', inputData);
        updateInputDot();
        cacheDraft();
    });
    $('closeStdin').checked = storage.get('closeInput', true);
    $('closeStdin').onchange = () => storage.set('closeInput', $('closeStdin').checked);
    $('terminalForm').onsubmit = e => { e.preventDefault(); sendInput(); };
    $('eofButton').onclick = () => sendInput(true);
    $('runButton').onclick = run;
    $('stopButton').onclick = stop;
    $('clearOutput').onclick = clearTerminal;
    document.querySelectorAll('[data-panel]').forEach(b => b.onclick = () => showPanel(b.dataset.panel));
    document.querySelectorAll('[data-language]').forEach(b => b.onclick = () => editor && switchLanguage(b.dataset.language));
    $('languageSelect').onchange = e => editor && switchLanguage(e.target.value);
    $('statusProblems').onclick = () => showPanel('problems');
    $('searchButton').onclick = () => { editor?.focus(); editor?.getAction('actions.find').run(); };
    $('terminalButton').onclick = () => { showPanel('output'); if (running) $('interactiveInput').focus(); };
    $('filesButton').onclick = () => document.body.classList.toggle('sidebar-hidden');
    $('editorFullscreen').onclick = () => {
        document.body.classList.toggle('focus-mode');
        $('editorFullscreen').title = document.body.classList.contains('focus-mode') ? 'Exit Full Screen' : 'Full Screen';
        editor?.layout();
    };
    $('downloadButton').onclick = () => {
        if (!editor) return;
        const blob = new Blob([models[language].getValue()], { type: 'text/plain;charset=utf-8' });
        const url = URL.createObjectURL(blob);
        const a = document.createElement('a');
        a.href = url; a.download = filenames[language]; a.click();
        setTimeout(() => URL.revokeObjectURL(url), 1000);
        toast('Downloaded ' + filenames[language]);
    };

    function showExamples() {
        showDialog('Insert Snippet', `<p class="dialog-description">Ready-made ${language === 'csharp' ? 'C#' : 'C++'} snippets to try and build on. Undo with Ctrl+Z.</p><div class="example-grid">${Object.entries(examples).map(([key, ex]) => `<button class="example-option" data-example="${key}">${icon(ex.icon)}<div><h3>${ex.title}</h3><p>${ex.description}</p></div><span>&#8599;</span></button>`).join('')}</div>`, 'Code Snippets');

        document.querySelectorAll('[data-example]').forEach(b => b.onclick = () => {
            if (!editor) return;
            const ex = examples[b.dataset.example];
            editor.pushUndoStop();
            editor.executeEdits('example', [{ range: models[language].getFullModelRange(), text: ex[language] }]);
            editor.pushUndoStop();
            editor.setPosition({ lineNumber: 1, column: 1 });
            editor.revealLine(1);
            $('appDialog').close();
            if (b.dataset.example !== 'hello') {
                inputData[language] = '';
                $('stdinEditor').value = '';
                storage.set('inputs', inputData);
                updateInputDot();
                toast('Run the snippet, then type the input in the console.');
            } else toast('Snippet inserted. Press F5 to run.');
            editor.focus();
        });
    }
    ['examplesButton', 'addExample', 'browseExamples', 'newExampleButton'].forEach(id => $(id).onclick = showExamples);

    $('shortcutsButton').onclick = () => {
        showDialog('Keyboard Shortcuts', `<p class="dialog-description">Keep your focus on the code. These shortcuts get you there faster.</p>${[
        ['Start', ['F5']], ['Quick start with the input below', ['Ctrl', 'Enter']], ['Stop', ['Shift', 'F5']], ['Trigger suggestion', ['Ctrl', 'Space']], ['Find', ['Ctrl', 'F']], ['Save', ['Ctrl', 'S']], ['Undo', ['Ctrl', 'Z']], ['Toggle line comment', ['Ctrl', '/']], ['Format document', ['Shift', 'Alt', 'F']]
    ].map(([label, keys]) => `<div class="shortcut-row"><span>${label}</span><span>${keys.map(k => `<kbd>${k}</kbd>`).join(' + ')}</span></div>`).join('')}<div class="dialog-bottom"><button class="confirm-button" id="closeShortcuts">Close</button></div>`, 'Keyboard');
        $('closeShortcuts').onclick = () => $('appDialog').close();
    };

    function showSettings() {
        showDialog('Options', `<div class="settings-row"><label for="fontSizeSetting">Font size</label><select id="fontSizeSetting">${[11, 12, 13, 14, 15, 16, 18, 20].map(n => `<option value="${n}" ${settings.fontSize == n ? 'selected' : ''}>${n} px</option>`).join('')}</select></div><div class="settings-row"><label for="minimapSetting">Minimap</label><input type="checkbox" id="minimapSetting" ${settings.minimap ? 'checked' : ''}></div><div class="settings-row"><label for="wrapSetting">Word wrap</label><input type="checkbox" id="wrapSetting" ${settings.wordWrap ? 'checked' : ''}></div><div class="settings-row"><label for="timeoutSetting">Run timeout</label><select id="timeoutSetting">${[10, 30, 60, 120].map(n => `<option value="${n}" ${settings.timeout == n ? 'selected' : ''}>${n} s</option>`).join('')}</select></div><div class="dialog-bottom"><button class="danger-button" id="resetFile">Restore default code</button><button class="confirm-button" id="saveSettings">OK</button></div>`, 'Text Editor');
        const apply = () => {
            settings.fontSize = Number($('fontSizeSetting').value);
            settings.minimap = $('minimapSetting').checked;
            settings.wordWrap = $('wrapSetting').checked;
            settings.timeout = Number($('timeoutSetting').value);
            storage.set('settings', settings);
            editor?.updateOptions({ fontSize: settings.fontSize, minimap: { enabled: settings.minimap }, wordWrap: settings.wordWrap ? 'on' : 'off' });
        };
        ['fontSizeSetting', 'minimapSetting', 'wrapSetting', 'timeoutSetting'].forEach(id => $(id).onchange = apply);
        $('saveSettings').onclick = () => { apply(); $('appDialog').close(); };
        $('resetFile').onclick = () => restoreDefaultCode(showSettings);
    }

    // Puts the template of the current language back into the file. Used by the Edit menu
    // and by the button in Options; "back" reopens Options when that is where it started.
    function restoreDefaultCode(back) {
        if (!editor || !currentProject) { toast('Open a project first.'); return; }
        const template = defaults[language];
        showDialog('Restore default code?', '<p class="dialog-description">The current file goes back to the default template. You can undo this with Ctrl+Z.</p><div class="dialog-bottom"><button class="cancel-button" id="cancelReset">Cancel</button><button class="danger-button" id="confirmReset">Restore</button></div>', 'Edit');
        $('cancelReset').onclick = () => { $('appDialog').close(); if (back) back(); };
        $('confirmReset').onclick = () => {
            const model = editor.getModel();
            editor.pushUndoStop();
            editor.executeEdits('reset', [{ range: model.getFullModelRange(), text: template }]);
            editor.pushUndoStop();
            $('appDialog').close();
            editor.setPosition({ lineNumber: 1, column: 1 });
            editor.revealLine(1);
            editor.focus();
            toast('The default code was restored.');
        };
    }
    $('settingsButton').onclick = showSettings;
    $('helpButton').onclick = () => showDialog('Get started', '<div class="dialog-description"><p><b>1. Create a project</b><br>Pick a name and a location, then choose the C# or C++ template. The folder button above the editor takes you back to recent projects.</p><p><b>2. Write your code</b><br>Errors appear under the line as you type and in the Error List. Click an entry to jump to it.</p><p><b>3. Run it</b><br>Press Start or F5. The real compiler builds your program and the output opens in a console window.</p><p><b>4. Send input</b><br>Type into the console for interactive input, or prepare data in the Input tab. The EOF button ends input.</p><p>Code is saved to the project folder on disk. Ctrl+S saves immediately, and Download Code gives you an extra copy.</p></div>', 'Welcome');
    $('aboutButton').onclick = () => showDialog('About CodeStudio', '<div class="dialog-description">CodeStudio is a local development environment for C# and C++, built on the Monaco editor, the real Roslyn C# compiler and GCC for C++.<br><br>Projects live on your disk, errors update as you type, and input and output are fully interactive.<br><br><span style="color:var(--vs-accent)">Build something worth running.</span></div>');

    $('maximizePanel').onclick = () => {
        panelExpanded = !panelExpanded;
        if (panelExpanded) {
            savedPanelHeight = $('bottomPanel').style.height;
            $('bottomPanel').style.height = Math.round(document.querySelector('.main-area').clientHeight * .64) + 'px';
        } else $('bottomPanel').style.height = savedPanelHeight;
        editor?.layout();
    };
    const resizer = $('panelResizer');
    resizer.addEventListener('pointerdown', e => {
        e.preventDefault();
        const initialY = e.clientY;
        const initialHeight = $('bottomPanel').offsetHeight;
        resizer.setPointerCapture(e.pointerId);
        document.body.style.userSelect = 'none';
        const move = event => {
            const max = document.querySelector('.main-area').clientHeight - 300;
            $('bottomPanel').style.height = Math.max(140, Math.min(max, initialHeight + initialY - event.clientY)) + 'px';
            panelExpanded = false;
            editor?.layout();
        };
        const end = () => {
            document.body.style.userSelect = '';
            resizer.removeEventListener('pointermove', move);
            resizer.removeEventListener('pointerup', end);
            resizer.removeEventListener('pointercancel', end);
        };
        resizer.addEventListener('pointermove', move);
        resizer.addEventListener('pointerup', end);
        resizer.addEventListener('pointercancel', end);
    });
    resizer.addEventListener('keydown', e => {
        if (e.key !== 'ArrowUp' && e.key !== 'ArrowDown') return;
        e.preventDefault();
        const max = document.querySelector('.main-area').clientHeight - 300;
        $('bottomPanel').style.height = Math.max(140, Math.min(max, $('bottomPanel').offsetHeight + (e.key === 'ArrowUp' ? 20 : -20))) + 'px';
    });

    document.addEventListener('keydown', e => {
        if (e.key === 'Escape' && document.body.classList.contains('focus-mode') && !$('appDialog').open) {
            document.body.classList.remove('focus-mode');
            editor?.layout();
        }
        if ($('appDialog').open || $('ideShell').classList.contains('hidden')) return;
        if (e.key === 'F5' || (e.ctrlKey || e.metaKey) && e.key === 'Enter') {
            e.preventDefault();
            if (e.shiftKey && e.key === 'F5') stop(); else run();
        }
        if ((e.ctrlKey || e.metaKey) && e.key.toLowerCase() === 's') {
            e.preventDefault(); saveWithFeedback();
        }
    });
    window.addEventListener('beforeunload', () => { cacheDraft(); runController?.abort(); });
    document.addEventListener('visibilitychange', () => { if (document.hidden) save(); });

    function setConnected(connected) {
        $('connectionStatus').innerHTML = '<span class="tiny-dot"></span>' + (connected ? 'Local - connected' : 'Server offline');
        $('connectionStatus').style.color = connected ? '' : 'var(--red)';
        $('connectionStatus').querySelector('.tiny-dot').style.background = connected ? '' : 'var(--red)';
    }
    async function checkConnection() {
        try { const response = await fetch('/api/health', { signal: AbortSignal.timeout(4000) }); setConnected(response.ok); }
        catch { setConnected(false); }
    }
    checkConnection();
    connectionTimer = setInterval(checkConnection, 30000);
    $('legacyImport').classList.toggle('hidden', !['csharp', 'cpp'].some(lang => hasCode(previousFiles[lang]) && previousFiles[lang] !== defaults[lang]));
    showStartScreen();
    loadLocationOptions();

    if (!window.require) {
        $('editor').innerHTML = '<div class="editor-loading">The editor could not load. Reload the page.</div>';
        return;
    }
    require.config({ paths: { vs: '/vendor/monaco/vs' } });
    require(['vs/editor/editor.main'], () => {
        monaco.editor.defineTheme('code-studio', {
            base: 'vs-dark', inherit: true,
            rules: [
                { token: 'comment', foreground: '6A9955', fontStyle: 'italic' },
                { token: 'keyword', foreground: '569CD6' },
                { token: 'keyword.control', foreground: 'C586C0' },
                { token: 'string', foreground: 'CE9178' },
                { token: 'string.escape', foreground: 'D7BA7D' },
                { token: 'number', foreground: 'B5CEA8' },
                { token: 'type', foreground: '4EC9B0' },
                { token: 'type.identifier', foreground: '4EC9B0' },
                { token: 'identifier', foreground: '9CDCFE' },
                { token: 'delimiter', foreground: 'D4D4D4' },
                { token: 'predefined', foreground: '569CD6' }
            ],
            colors: {
                'editor.background': '#1e1e1e', 'editor.foreground': '#d4d4d4',
                'editorLineNumber.foreground': '#858585', 'editorLineNumber.activeForeground': '#c6c6c6',
                'editor.lineHighlightBackground': '#282828', 'editor.lineHighlightBorder': '#00000000',
                'editor.selectionBackground': '#264f78', 'editor.inactiveSelectionBackground': '#3a3d41',
                'editorCursor.foreground': '#aeafad', 'editorIndentGuide.background1': '#404040',
                'editorIndentGuide.activeBackground1': '#707070', 'editorWhitespace.foreground': '#3b3b3b',
                'editorWidget.background': '#252526', 'editorWidget.border': '#454545',
                'editorSuggestWidget.background': '#252526', 'editorSuggestWidget.border': '#454545',
                'editorSuggestWidget.selectedBackground': '#04395e', 'editorHoverWidget.background': '#252526',
                'editorHoverWidget.border': '#454545', 'editorError.foreground': '#f48771',
                'editorWarning.foreground': '#cca700', 'minimap.background': '#1e1e1e',
                'scrollbarSlider.background': '#42424266', 'scrollbarSlider.hoverBackground': '#4f4f5399',
                'editorBracketHighlight.foreground1': '#ffd700', 'editorBracketHighlight.foreground2': '#da70d6',
                'editorBracketHighlight.foreground3': '#179fff', 'focusBorder': '#007acc',
                'input.background': '#3c3c3c', 'input.border': '#3c3c3c', 'button.background': '#0e639c'
            }
        });
        const stored = storage.get('files', {});
        for (const lang of ['csharp', 'cpp']) {
            models[lang] = monaco.editor.createModel(hasCode(stored[lang]) ? stored[lang] : defaults[lang], lang, monaco.Uri.parse('file:///' + filenames[lang]));
            models[lang].updateOptions({ tabSize: 4, insertSpaces: true });
            models[lang].onDidChangeContent(() => {
                if (replaceModelContent || !currentProject || currentProject.language !== lang) return;
                modelDirty = true;
                cacheDraft();
                if (language === lang) scheduleAnalyze();
                $('saveStatus').innerHTML = icon('cloud') + '<span>Saving changes...</span>';
                clearTimeout(saveTimer); saveTimer = setTimeout(save, 300);
            });
        }
        $('editor').replaceChildren();
        editor = monaco.editor.create($('editor'), {
            model: models[language], theme: 'code-studio',
            fontFamily: "StudioMono, 'DejaVu Sans Mono', monospace", fontSize: settings.fontSize,
            fontLigatures: true, lineHeight: 20, padding: { top: 6, bottom: 6 },
            minimap: { enabled: settings.minimap, maxColumn: 70, renderCharacters: false, scale: 1, size: 'fit' },
            scrollBeyondLastLine: false, smoothScrolling: true, cursorSmoothCaretAnimation: 'on',
            cursorBlinking: 'smooth', automaticLayout: true, tabSize: 4,
            insertSpaces: true, wordWrap: settings.wordWrap ? 'on' : 'off',
            bracketPairColorization: { enabled: true }, guides: { indentation: true, bracketPairs: false },
            occurrencesHighlight: 'off',
            renderLineHighlight: 'all', renderWhitespace: 'selection', folding: true,
            lineNumbersMinChars: 3, glyphMargin: true, overviewRulerLanes: 2,
            hideCursorInOverviewRuler: true, overviewRulerBorder: false,
            scrollbar: { verticalScrollbarSize: 7, horizontalScrollbarSize: 7, useShadows: false },
            suggest: { showWords: true, preview: true }, quickSuggestions: true,
            fixedOverflowWidgets: true, accessibilitySupport: 'auto', ariaLabel: 'Code editor ' + filenames[language],
            unicodeHighlight: { ambiguousCharacters: false, invisibleCharacters: false, nonBasicASCII: false },
            stickyScroll: { enabled: false }
        });
        editor.onDidChangeCursorPosition(updateCursor);
        editor.addCommand(monaco.KeyMod.CtrlCmd | monaco.KeyCode.Enter, run);
        editor.addCommand(monaco.KeyCode.F5, run);
        editor.addCommand(monaco.KeyMod.Shift | monaco.KeyCode.F5, stop);
        editor.addCommand(monaco.KeyMod.CtrlCmd | monaco.KeyCode.KeyS, saveWithFeedback);
        registerLanguageTools();
        $('stdinEditor').value = inputData[language] || '';
        switchLanguage(language);
        document.fonts.ready.then(() => monaco.editor.remeasureFonts());
        window.codeStudio = { editor, models, run, stop, switchLanguage, showPanel, save, restoreDefaultCode: () => restoreDefaultCode(), get project() { return currentProject; }, get language() { return language; }, get running() { return running; } };
        if (pendingProject) { const pending = pendingProject; pendingProject = null; activateProject(pending.project, pending.options); }
    }, error => {
        console.error(error);
        $('editor').innerHTML = '<div class="editor-loading">The editor could not start. Reload the page.</div>';
    });

    function registerLanguageTools() {
        const snippets = {
            csharp: [
                ['cw', 'Console.WriteLine($0);', 'Print a line'],
                ['cr', 'Console.ReadLine()$0', 'Read input'],
                ['for', 'for (int ${1:i} = 0; ${1:i} < ${2:10}; ${1:i}++)\n{\n    $0\n}', 'for loop'],
                ['foreach', 'foreach (var ${1:item} in ${2:collection})\n{\n    $0\n}', 'foreach loop'],
                ['if', 'if (${1:condition})\n{\n    $0\n}', 'if statement'],
                ['class', 'class ${1:MyClass}\n{\n    $0\n}', 'Class declaration'],
                ['main', 'static void Main(string[] args)\n{\n    $0\n}', 'Entry point'],
                ['try', 'try\n{\n    $0\n}\ncatch (Exception ex)\n{\n    Console.WriteLine(ex.Message);\n}', 'Exception handling']
            ],
            cpp: [
                ['cout', 'cout << ${1:"Hello, World!"} << endl;$0', 'Print a line'],
                ['cin', 'cin >> ${1:variable};$0', 'Read input'],
                ['for', 'for (int ${1:i} = 0; ${1:i} < ${2:10}; ${1:i}++)\n{\n    $0\n}', 'for loop'],
                ['if', 'if (${1:condition})\n{\n    $0\n}', 'if statement'],
                ['main', 'int main()\n{\n    $0\n    return 0;\n}', 'Entry point'],
                ['include', '#include <${1:iostream}>$0', 'Include a header'],
                ['vector', 'vector<${1:int}> ${2:values} = { $0 };', 'Dynamic array'],
                ['while', 'while (${1:condition})\n{\n    $0\n}', 'while loop']
            ]
        };
        for (const lang of ['csharp', 'cpp']) {
            monaco.languages.registerCompletionItemProvider(lang, {
                triggerCharacters: ['.'],
                async provideCompletionItems(model, position, context, token) {
                    const word = model.getWordUntilPosition(position);
                    const range = { startLineNumber: position.lineNumber, endLineNumber: position.lineNumber, startColumn: word.startColumn, endColumn: word.endColumn };
                    const result = snippets[lang].map(([label, insertText, detail]) => ({ label, insertText, detail, range, kind: monaco.languages.CompletionItemKind.Snippet, insertTextRules: monaco.languages.CompletionItemInsertTextRule.InsertAsSnippet }));
                    const prefix = model.getValueInRange({ startLineNumber: position.lineNumber, startColumn: 1, endLineNumber: position.lineNumber, endColumn: position.column });
                    if (lang === 'csharp' && /\.\w*$/.test(prefix)) {
                        const controller = new AbortController();
                        const subscription = token.onCancellationRequested(() => controller.abort());
                        try {
                            const response = await fetch('/api/completions', {
                                method: 'POST', headers: { 'Content-Type': 'application/json' }, signal: controller.signal,
                                body: JSON.stringify({ code: model.getValue(), offset: model.getOffsetAt(position) })
                            });
                            if (response.ok) {
                                const completions = await response.json();
                                if (completions.length) return { suggestions: completions.map(item => ({ ...item, range, sortText: '0' + item.label, kind: item.kind === 'method' ? monaco.languages.CompletionItemKind.Method : monaco.languages.CompletionItemKind.Property, insertTextRules: monaco.languages.CompletionItemInsertTextRule.InsertAsSnippet })) };
                            }
                        } catch { /* Suggestions remain available while offline. */ }
                        finally { subscription.dispose(); }
                    }
                    return { suggestions: result };
                }
            });
        }
        monaco.languages.registerDocumentFormattingEditProvider('csharp', {
            async provideDocumentFormattingEdits(model, options, token) {
                const version = model.getVersionId();
                try {
                    const response = await fetch('/api/format', {
                        method: 'POST', headers: { 'Content-Type': 'application/json' },
                        body: JSON.stringify({ code: model.getValue(), offset: 0 })
                    });
                    if (!response.ok || token.isCancellationRequested || model.getVersionId() !== version) return [];
                    const result = await response.json();
                    return [{ range: model.getFullModelRange(), text: result.code }];
        } catch { toast('Could not format the code. Check the server connection.'); return []; }
            }
        });
    }
})();
