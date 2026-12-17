(() => {
    'use strict';
    try {
        const $ = id => document.getElementById(id);
        const bar = $('menuBar');
        const closeAll = () => document.querySelectorAll('.vs-menu.open').forEach(menu => menu.classList.remove('open'));
        if (bar) {
            bar.addEventListener('click', event => {
                const item = event.target.closest('[data-cmd],[data-act]');
                if (item) {
                    closeAll();
                    if (item.dataset.cmd) { const target = $(item.dataset.cmd); if (target) target.click(); return; }
                    const act = item.dataset.act;
                    const studio = window.codeStudio;
                    if (act === 'save') studio && studio.save();
                    else if (act === 'run') { const button = $('runButton'); if (button) button.click(); }
                    else if (act === 'stop') { const button = $('stopButton'); if (button) button.click(); }
                    else if (act === 'find') { const button = $('searchButton'); if (button) button.click(); }
                    else if (act === 'restore') studio && studio.restoreDefaultCode();
                    else if (act.startsWith('panel:')) {
                        const tab = document.querySelector('.panel-tab[data-panel="' + act.slice(6) + '"]');
                        if (tab) tab.click();
                    }
                    return;
                }
                const button = event.target.closest('.vs-menu-button');
                if (!button) { closeAll(); return; }
                const menu = button.closest('.vs-menu');
                const wasOpen = menu.classList.contains('open');
                closeAll();
                if (!wasOpen) menu.classList.add('open');
            });
            bar.addEventListener('pointerover', event => {
                if (!bar.querySelector('.vs-menu.open')) return;
                const menu = event.target.closest('.vs-menu');
                if (!menu || menu.classList.contains('open')) return;
                closeAll();
                menu.classList.add('open');
            });
            document.addEventListener('click', event => { if (!event.target.closest('#menuBar')) closeAll(); });
            document.addEventListener('keydown', event => { if (event.key === 'Escape') closeAll(); });
        }
        const newProject = $('startTemplatesAction');
        if (newProject) newProject.addEventListener('click', () => { const name = $('projectNameInput'); if (name) name.focus(); });
    } catch (error) { console.error(error); }
})();
