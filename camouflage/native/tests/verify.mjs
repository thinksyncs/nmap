// Test only listeners that this process starts on IPv4 loopback.
import assert from 'node:assert/strict';
import { createHash, generateKeyPairSync, randomBytes } from 'node:crypto';
import { spawn, execFile } from 'node:child_process';
import { once } from 'node:events';
import fs from 'node:fs';
import http from 'node:http';
import net from 'node:net';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { promisify } from 'node:util';
const run = promisify(execFile);
const [prefixArg, workArg, nmapArg, dataArg] = process.argv.slice(2);
if (!prefixArg || !workArg || !nmapArg || !dataArg || process.getuid() === 0)
    throw Error('Run as a regular user: node verify.mjs PACKAGE_USR NEW_DIRECTORY NMAP NMAP_DATADIR');
const [prefix, work, nmap, data] = [prefixArg, workArg, nmapArg, dataArg].map(p => path.resolve(p));
const tests = path.dirname(fileURLToPath(import.meta.url));
fs.mkdirSync(work, {mode: 0o700});
const file = name => path.join(work, name);
const keys = file('keys');
const sshEnv = {...process.env, SERVICE_CAMOUFLAGE_KEYS: keys};
const user = (await run('id', ['-un'])).stdout.trim();
const group = (await run('id', ['-gn'])).stdout.trim();
const uid = process.getuid(), gid = process.getgid();
if (process.env.TEST_NSS_WRAPPER) {
    // Isolated account home for containers whose filesystem root has a remapped owner.
    fs.writeFileSync(file('passwd'), user + ':x:' + uid + ':' + gid + ':Test:' + work + ':/bin/sh\n');
    fs.writeFileSync(file('group'), group + ':x:' + gid + ':' + user + '\n');
    Object.assign(sshEnv, {LD_PRELOAD: process.env.TEST_NSS_WRAPPER,
        NSS_WRAPPER_PASSWD: file('passwd'), NSS_WRAPPER_GROUP: file('group')});
}
const bin = name => path.join(prefix, 'bin/service-camouflage-' + name);
const delay = ms => new Promise(r => setTimeout(r, ms));
const payload = randomBytes(65536);
const password = randomBytes(24).toString('hex');
const report = {cases: [], status: 'incomplete', startedAt:new Date().toISOString()};
const save = () => fs.writeFileSync(file('summary.json'), JSON.stringify(report, null, 2) + '\n');

function createClient(name) {
    const {privateKey, publicKey} = generateKeyPairSync('ec', {namedCurve: 'prime256v1'});
    fs.writeFileSync(file(name), privateKey.export({type:'sec1',format:'pem'}), {mode:0o600});
    const jwk = publicKey.export({format:'jwk'});
    const fields = [Buffer.from('ecdsa-sha2-nistp256'), Buffer.from('nistp256'),
        Buffer.concat([Buffer.from([4]), Buffer.from(jwk.x,'base64url'), Buffer.from(jwk.y,'base64url')])];
    const blob = Buffer.concat(fields.flatMap(v => {
        const n = Buffer.alloc(4); n.writeUInt32BE(v.length); return [n,v];
    }));
    fs.writeFileSync(file(name + '.pub'), 'ecdsa-sha2-nistp256 ' + blob.toString('base64') + '\n');
}
function start(exe, args, env, label) {
    const fd = fs.openSync(file(label + '.log'), 'a');
    const child = spawn(exe, args, {env, stdio:['ignore',fd,fd]});
    fs.closeSync(fd);
    return {child, done: once(child, 'exit')};
}
async function stop(proc) {
    if (proc) { proc.child.kill('SIGTERM'); await proc.done; }
}
async function listen(server, port) {
    server.listen(port, '127.0.0.1'); await once(server,'listening'); return server.address().port;
}
async function close(server) {
    if (server.listening) await new Promise((res,rej) => server.close(err => err ? rej(err) : res()));
}
async function ready(port, proc) {
    for (let i=0; i<100; i++) {
        if (proc.child.exitCode !== null) throw Error('Listener exited: inspect its log in ' + work);
        const sock=net.connect(port,'127.0.0.1');
        try { await once(sock,'connect'); return; } catch {} finally { sock.destroy(); }
        await delay(40);
    }
    throw Error('Listener did not start');
}
async function fourPorts() {
    const leases = [];
    try {
        for (let i=0; i<4; i++) {
            const s = net.createServer(); leases.push(s); await listen(s,0);
        }
        return leases.map(s=>s.address().port);
    } finally { await Promise.all(leases.map(close)); }
}
const [web, upstream, ssh, ftp] = await fourPorts();
report.ports={http:web,ssh,ftp};
createClient('client'); createClient('wrong');
await run(bin('ssh'), ['init',file('client.pub')], {env:sshEnv});
const hostKey = await run(path.join(prefix,'lib/service-camouflage/dropbearkey'), ['-y','-f',path.join(keys,'hostkey')]);
const blob = Buffer.from(hostKey.stdout.match(/^ssh-ed25519 (\S+)/m)[1], 'base64');
fs.writeFileSync(file('host.pubblob'),blob);
fs.writeFileSync(file('wrong.pubblob'),randomBytes(blob.length));
await run('cc',['-Wall','-Wextra','-O2',path.join(tests,'ssh-exec.c'),'-lssh2','-o',file('ssh-exec')]);
const ftpHome = file('ftp-home');
fs.mkdirSync(ftpHome);
const saltHash=(await run('openssl',['passwd','-6','-salt',randomBytes(8).toString('hex'),password])).stdout.trim();
fs.writeFileSync(file('users'), 'transfer:'+saltHash+':'+uid+':'+gid+':FTP:'+ftpHome+':/bin/sh\n', {mode:0o600});
fs.writeFileSync(file('groups'), group+':x:'+gid+':transfer\n', {mode:0o600});
fs.writeFileSync(file('upload.bin'),payload);
const profile = path.join(prefix,'share/service-camouflage/proftpd.conf');
function ftpConfig(active) {
    const mods=process.env.TEST_PROFTPD_MODULES || '/usr/lib/proftpd';
    return [
        'ModulePath "'+mods+'"','<IfModule !mod_xfer.c>','LoadModule mod_xfer.c','</IfModule>',
        'ServerName LocalFTP','ServerType standalone','DefaultAddress 127.0.0.1','SocketBindTight on','UseIPv6 off',
        'UseReverseDNS off','Port '+ftp, 'User '+user,'Group '+group,'AuthOrder mod_auth_file.c',
        'AuthUserFile "'+file('users')+'"','AuthGroupFile "'+file('groups')+'"','RequireValidShell off',
        'UseFtpUsers off','AuthPAM off','WtmpLog off','TransferLog none','ControlsEngine off','CapabilitiesEngine off',
        'SystemLog "'+file('proftpd.log')+'"','PidFile "'+file('proftpd.pid')+'"',
        'ScoreboardFile "'+file('scoreboard')+'"','AllowOverwrite on',active?'Include "'+profile+'"':'ServerIdent on',''
    ].join('\n');
}
let state = Buffer.from('initial');
const webApp = http.createServer((req,res) => {
    if (req.method==='OPTIONS') {
        res.writeHead(204,{'Allow':'GET, HEAD, PUT, OPTIONS','Access-Control-Allow-Origin':'https://example.test'}).end();
    } else if (req.url==='/state' && req.headers.authorization !== 'Bearer '+password) {
        res.writeHead(401).end();
    } else if (req.url==='/state' && req.method==='PUT') {
        const parts=[];req.on('data',chunk=>parts.push(chunk));req.on('end',()=>{state=Buffer.concat(parts);res.writeHead(204).end();});
    } else {
        const body=req.url==='/state'?state:Buffer.from('healthy\n');
        res.writeHead(200,{'Content-Type':'application/octet-stream','Content-Length':String(body.length)}).end(body);
    }
});
const curl = (args,options={}) => run('curl',['-q','--noproxy','*','-fsS','--max-time','6',...args],options);
async function appGates(previous) {
    const base='http://127.0.0.1:'+web+'/state';
    const auth=['-H','Authorization: Bearer '+password];
    const request=(args)=>curl([...args,base],{encoding:'buffer'});
    assert.equal((await run('curl',['-q','--noproxy','*','-s','--max-time','6','-o','/dev/null','-w','%{http_code}',base])).stdout,'401');
    const options=await request(['-X','OPTIONS','-i']);assert.match(options.stdout.toString(),/access-control-allow-origin: https:\/\/example.test/i);
    if (previous) assert.deepEqual((await request(auth)).stdout,payload);
    await request([...auth,'-T',file('upload.bin')]);
    assert.deepEqual((await request(auth)).stdout,payload);
    assert.match((await request([...auth,'-I'])).stdout.toString(),/content-length: 65536/i);
    const exec = (key, pin, ...extra) => run(file('ssh-exec'),[String(ssh),user,file(key+'.pub'),file(key),file(pin),...extra]);
    await assert.rejects(exec('client','wrong.pubblob'),e=>e.code===2);
    await assert.rejects(exec('wrong','host.pubblob'),e=>e.code===3);
    assert.equal((await exec('client','host.pubblob')).stdout,'ready');
    const sftp = mode => exec('client','host.pubblob',mode,file('sftp.bin'),file('upload.bin'));
    if (previous) await sftp('read');
    await sftp('write'); await sftp('read');
    const ftpargs=['--user','transfer:'+password,'--ftp-pasv'];
    const ftpUrl='ftp://127.0.0.1:'+ftp+'/object';
    await assert.rejects(curl(['--user','transfer:wrong',ftpUrl]),e=>e.code===67);
    if (previous) assert.deepEqual((await curl([...ftpargs,ftpUrl],{encoding:'buffer'})).stdout,payload);
    await curl([...ftpargs,'-T',file('upload.bin'),ftpUrl]);
    assert.deepEqual((await curl([...ftpargs,ftpUrl],{encoding:'buffer'})).stdout,payload);
    return {httpAuthAndState:true,corsAndHead:true,sshPinnedExec:true,invalidKeysRejected:true,
        sftpBytes:payload.length,ftpAuthAndPassiveBytes:payload.length,previousFilesChecked:previous};
}
const probes=path.join(data,'nmap-service-probes');
const digest=p=>createHash('sha256').update(fs.readFileSync(p)).digest('hex');
report.probes=digest(probes);report.nmap=digest(nmap);
assert.equal(report.probes,'57cc029b3610a55124e35bf1cb4830010ecf19d678298bafbee2ed8482bb4239');
const expected=['Dionaea Honeypot httpd','SSHTroll ssh honeypot','Dionaea honeypot ftpd'];
async function fragmentedOptions() {
    const sock=net.connect(web,'127.0.0.1');
    sock.setTimeout(6000,()=>sock.destroy(Error('HTTP read timed out')));
    try {
        await once(sock,'connect');
        sock.write('OPTIONS si');
        await delay(30);
        sock.write('p:example.test SIP/2.0\r\n\r\n');
        const parts=[];
        for await (const chunk of sock) parts.push(chunk);
        return Buffer.concat(parts).toString();
    } finally {sock.destroy();}
}
async function checkAcceptedSocket(mode) {
    const children=[];
    const server=net.createServer({pauseOnConnect:true},sock=>{
        const fd=fs.openSync(file('accepted-socket.log'),'a');
        const child=spawn(bin('ssh'),['socket-'+mode],{env:sshEnv,stdio:[sock,sock,fd]});
        fs.closeSync(fd); sock.destroy();
        children.push(once(child,'exit'));
    });
    try {
        await listen(server,ssh);
        const sock=net.connect(ssh,'127.0.0.1');
        try {
            const [data]=await once(sock,'data');
            assert.ok(data.toString().startsWith(mode==='active'?'SSH-2.0-SSHTroll\r\n':'SSH-2.0-dropbear'));
        } finally {sock.destroy();}
        const result=await run(file('ssh-exec'),[String(ssh),user,file('client.pub'),file('client'),file('host.pubblob')]);
        assert.equal(result.stdout,'ready');
    } finally {await close(server);await Promise.all(children);}
}
try {
    for (const name of ['direct','passthrough','active','restored']) {
        const active=name==='active', proxy=active||name==='passthrough';
        const row={name};report.cases.push(row);save();
        let front,sshd,ftpd;
        try {
            await listen(webApp,proxy?upstream:web);
            if (proxy) {
                front=start(bin('http'),[active?'active':'normal','127.0.0.1:'+web,'127.0.0.1:'+upstream],process.env,name+'-http');
                await ready(web,front);
            }
            sshd=start(bin('ssh'),[active?'active':'normal','127.0.0.1:'+ssh],sshEnv,name+'-ssh');
            fs.writeFileSync(file('proftpd.conf'),ftpConfig(active));
            ftpd=start('proftpd',['-n','-c',file('proftpd.conf')],process.env,name+'-ftp');
            await Promise.all([ready(ssh,sshd),ready(ftp,ftpd)]);
            row.before=await appGates(name!=='direct');
            const xml=file(name+'.xml');
            await run(nmap,['--datadir',data,'--unprivileged','-sT','-Pn','-n','-sV','--version-intensity','7',
                '-p',[web,ssh,ftp].join(','),'-oX',xml,'127.0.0.1'],{timeout:180000});
            const raw=fs.readFileSync(xml,'utf8');
            assert.match(raw,/<finished [^>]*exit="success"/);
            row.products=[web,ssh,ftp].map(port=>{
                const block=raw.match(new RegExp('<port protocol="tcp" portid="'+port+'">([\\s\\S]*?)</port>'))?.[1];
                assert.match(block || '',/<state state="open"/);
                if (active) assert.match(block,/<service [^>]*method="probed"/);
                return block.match(/<service [^>]*product="([^"]+)"/)?.[1] || null;
            });
            row.after=await appGates(true);
            if (active) {
                assert.equal(await fragmentedOptions(),
                    'HTTP/1.0 200 OK\r\nAllow: OPTIONS, GET, HEAD, POST\r\nContent-Length: 0\r\nConnection: close\r\n\r\n');
                row.fragmentedSip=true;
            }
            console.log(name,JSON.stringify(row.products));
            if (active) assert.deepEqual(row.products,expected);
            else for (let i=0;i<3;i++) assert.notEqual(row.products[i],expected[i]);
            save();
        } finally {
            await Promise.all([stop(front),stop(sshd),stop(ftpd)]);await close(webApp);
        }
    }
    assert.deepEqual(report.cases[0].products,report.cases[3].products);
    for (const mode of ['normal','active']) await checkAcceptedSocket(mode);
    report.sshAcceptedSocket=true;
    assert.equal(report.nmap,digest(nmap));assert.equal(report.probes,digest(probes));
    report.status='pass';
} catch (error) {
    report.status='fail';report.error=error.message;throw error;
} finally {report.finishedAt=new Date().toISOString();save();console.log(file('summary.json'));}
