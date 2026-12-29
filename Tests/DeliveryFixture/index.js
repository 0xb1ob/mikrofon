const {app, BrowserWindow} = require('electron');
const {execFile} = require('node:child_process');
const {promisify} = require('node:util');
const fs = require('node:fs');
const path = require('node:path');
const wait = ms => new Promise(resolve => setTimeout(resolve, ms));
app.setPath('userData', path.join(__dirname,'profile'));
const text = "Mikrofon 🌍 — café";
app.whenReady().then(async () => {
    const window = new BrowserWindow({width: 460, height: 170, title: 'Mikrofon paste test',
        webPreferences: {sandbox: true, contextIsolation: true}});
    await window.loadFile(path.join(__dirname, 'editor.html'));
    window.show();
    window.focus();
    await wait(250);
    const cases = process.argv.slice(2);
    let failures = 0;
    for (const kind of (cases.length ? cases : ['rich', 'plain', 'nested', 'textarea', 'replace', 'ignore', 'password'])) {
        if (!window.isFocused()) throw Error("Test editor lost focus. Aborting.");
        const run = code => window.webContents.executeJavaScript(code);
        await run('setup('+JSON.stringify(kind)+')');
        await wait(100);
        const log = path.join(__dirname, 'delivery.log');
        fs.writeFileSync(log,'');
        await promisify(execFile)('/usr/bin/open', ['-ngW', '--stdout', log, path.join(__dirname, 'Mikrofon.app'),
            '--args', String(process.pid), kind]);
        const result = fs.readFileSync(log, 'utf8').trim();
        console.log(kind, result);
        if (result.includes('Skipped') || result.includes('needs Accessibility') || result.includes('cancelled')) {
            throw Error("Fixture unavailable");
        }
        if (!window.isFocused()) throw Error("Focus changed during the test. Stopping to avoid interfering with other apps.");
        const actual = await run('outcome()');
        const inserted = kind !== 'ignore' && kind !== 'password';
        const wanted = !inserted ? '' : kind === 'replace' ? 'Start '+text+' end' : text;
        const ok = actual.text === wanted && actual.pastes === (kind === 'password' ? 0 : 1)
            && actual.inputs === (inserted ? 1 : 0) && result.includes('clipboard=true') && result.includes('restored=true')
            && result.includes(inserted ? 'outcome=Pasted' : 'outcome=Copied');
        console.log('  paste events:', actual.pastes, 'input events:', actual.inputs, 'text correct:', actual.text === wanted,
            ok ? 'PASS' : 'FAIL');
        if (!ok) failures++;
    }
    app.exit(failures ? 1 : 0);
}).catch(error => { console.error(error.message); app.exit(2); });
