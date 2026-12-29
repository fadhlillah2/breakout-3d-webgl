#!/usr/bin/env bash
# release-gate.sh - hook PreToolUse: blokir push, PR, release, tag bernama, gh api tulis ke /pulls, /releases, /git/refs, pendaratan.py terbitkan, dan perintah bertoken deploy dari dalam sesi; rute otorisasi = env SDLC_RELEASE_APPROVAL yang ter-export di sesi yang melahirkan hook ini.
# Cakupan: tool Bash dan Monitor (tool MCP deploy butuh hook project sendiri); perintah diurai per segmen shell (sambungan baris dilebur; baris baru, backtick, $(, <(, dan >( ikut memisah), git/gh dicari di posisi mana pun segmen, teks bash -c/watch/ssh dan substitusi berkutip diurai ulang, alias git sekali-pakai (-c alias.*) dan git config alias.* yang nama atau nilainya memuat kata push, tag, pr, atau release ikut diblokir, pola seluruh-string versi lama untuk push/PR/release tetap berlaku (gate tidak lebih longgar darinya); perintah yang memasang SDLC_RELEASE_APPROVAL (prefiks NAMA=nilai, export/env/declare/typeset/readonly/local, ${NAMA:=}, penugasan os.environ[...] = atau kunci "NAMA": JSON di argumen program non-baca) ikut diblokir karena sesi claude/spawn_child anak mewarisinya; token deploy lolos hanya di perintah baca (cat/grep/ls/find tanpa -exec/...; cd tidak termasuk), dan git baca/commit tanpa -c, prefiks env, atau opsi yang menjalankan program, dan tidak lolos bila perintahnya memuat shell (| bash, xargs, eval); kemunculan literal path absolut project atau toplevel (juga realpath-nya) yang berdiri sebagai kata sendiri sebelum << pertama, sebagai argumen program lokal (cd, git, python3, cp, ...) atau sebagai program di bawah root, di perintah tanpa shell, hanya dicari token deploy di ekor path polosnya tanpa segmen ..; perintah yang gagal diurai jatuh ke pola regex (gagal-tertutup); keputusan dicatat ke .claude/sdlc-hook.log di toplevel repo (di luar git atau tanpa .claude/ di sana: CLAUDE_PROJECT_DIR; log tidak ditulis bila log atau direktori .claude-nya berupa symlink atau realpath-nya di luar repo, dibuat 0600, allow tanpa teks perintah, block berikut perintah tersaring, target string JSON); prasyarat python3.
PROJ="${CLAUDE_PROJECT_DIR:-$PWD}"
# Log hook di toplevel repo seperti marker sdlc-run.sh; di luar git (atau tanpa .claude di toplevel) di CLAUDE_PROJECT_DIR.
TOP=$(git -C "$PROJ" rev-parse --show-toplevel 2>/dev/null) && [ -n "$TOP" ] || TOP=$PROJ
ROOT=$TOP; [ -d "$ROOT/.claude" ] || ROOT=$PROJ
IN=$(cat)
# Badan python dibaca lewat heredoc di luar $(...): bash 3.2 (/bin/bash macOS) salah mengurai kutip di heredoc yang ada di dalam substitusi perintah.
SCRIPT=; IFS= read -r -d '' SCRIPT <<'PY' || true
import sys, json, re, os, shlex, datetime
root, top = sys.argv[1].rstrip('/') + '/', sys.argv[2]
# Path absolut project dan toplevel (juga realpath-nya) boleh berkomponen deploy: kemunculan literal yang berdiri sebagai kata sebelum << pertama diganti penanda sebelum diurai, dan token penanda+ekor polos di program lokal atau sebagai program di bawah root hanya diperiksa ekornya.
AKAR = sorted({os.path.normpath(p) for q in (sys.argv[3] if len(sys.argv) > 3 else '', top) if q and os.path.isabs(q) for p in (q, os.path.realpath(q))} - {'/'}, key=len, reverse=True)
AKAR_RE = re.compile('(?:' + '|'.join(map(re.escape, AKAR)) + r')(?![A-Za-z0-9._@%+,:=-])') if AKAR else None
POLOS = re.compile(r'[A-Za-z0-9._@%+,:=/-]*')
EKOR = re.compile(r'(?:/[A-Za-z0-9._@%+,:=-]*)*')
LOKAL = {'cd', 'pushd', 'git', 'python', 'python3', 'node', 'npm', 'pytest', 'mkdir', 'cp', 'mv', 'rm', 'touch', 'tee', 'ln', 'chmod', 'printf', 'echo', 'cat', 'head', 'tail', 'grep', 'ls', 'wc', 'sha256sum', 'diff', 'stat', 'file', 'test', '[', 'sdlc-run.sh'}
def tandai(c):
    # Kiri: awal teks, spasi/tab, ; & | ( < > (boleh lewat kutip pembuka); kanan: ekor polos, kutip penutup yang sama, lalu akhir teks, spasi/tab, ; & | ) < >; root di luar path polos wajib berkutip; ejaan terpecah dan badan heredoc/here-string (sesudah << pertama) tak pernah ditandai.
    if not AKAR_RE or '\x01' in c:
        return c
    out, i = [], 0
    for m in AKAR_RE.finditer(c, 0, c.find('<<') if '<<' in c else len(c)):
        s, e = m.start(), m.end()
        q = c[s - 1] if s and c[s - 1] in '"\'' else ''
        k = s - len(q)
        if k and c[k - 1] not in ' \t;&|(<>':
            continue
        j = EKOR.match(c, e).end()
        if (q or POLOS.fullmatch(m.group())) and c[j:j + len(q)] == q and (j + len(q) == len(c) or c[j + len(q)] in ' \t;&|)<>'):
            out += [c[i:s], '\x01%d\x01' % AKAR.index(m.group())]
            i = e
    return ''.join(out) + c[i:]
def pulih(x):
    # Perintah yang memuat \x01 mentah tak pernah ditandai, jadi \x01<angka>\x01 di sana bukan penanda dan tidak dipulihkan.
    if '\x01' in cmd:
        return x
    return re.sub(r'\x01(\d+)\x01', lambda m: AKAR[int(m.group(1))], x)
def ekor_akar(x):
    # Ekor sesudah penanda root, atau None bila token bukan penanda + ekor polos tanpa segmen ..
    m = re.fullmatch('\x01\\d+\x01(' + EKOR.pattern + ')', x)
    return m.group(1) if m and '..' not in m.group(1).split('/') else None
# Fallback regex (perintah tak terurai) hanya mengecualikan awalan persis cd "<root>" && atau ;.
AWAL_CD = re.compile(r'^[ \t]*cd[ \t]+(["\']?)(?:' + '|'.join(map(re.escape, AKAR)) + r')/?\1[ \t]*(?:&&|;)') if AKAR else None
d = json.load(sys.stdin)
tool = d.get('tool_name', ''); ti = d.get('tool_input') or {}
def saring(s):
    # Rahasia inline (header Authorization, VAR=token/_PAT/_PASS, --token X, "api_key": "x", -u user:pass, -pSANDI, sshpass -p/login -p/--password X, URL kredensial@) tidak boleh mengendap di log hook.
    s = re.sub(r'(?i)((?<![\w-])(?:bearer|basic|token)\s+|(?:authorization|token|api[_-]?key|secret|password|passwd)\s*[:=]\s*(?:(?:bearer|basic|token)\s+)?)\S+', r'\1<REDACTED>', str(s))
    s = re.sub(r'(?i)(--?(?:token|api[-_]?key|password|passwd|secret|auth)[\s=])\S+', r'\1<REDACTED>', s)
    s = re.sub(r'(?i)(\\?"[A-Za-z_]*(?:api[_-]?key|token|secret|password|passwd)[A-Za-z_]*\\?"\s*:\s*)\\?"[^"\\]*\\?"', r'\1"<REDACTED>"', s)
    s = re.sub(r'(?i)(\bcookie:\s*)[^"\']+', r'\1<REDACTED>', s)
    s = re.sub(r'((?:^|\s)(?:-u|-U|--user|--proxy-user)[\s=])\S+', r'\1<REDACTED>', s)
    s = re.sub(r'((?:^|\s)-p)(?=\S)\S+', r'\1<REDACTED>', s)
    s = re.sub(r'//[^\s/@]+@', '//<REDACTED>@', s)
    s = re.sub(r'(?i)(\bsshpass\s+-p\s+|\blogin\b[^;&|]*?\s-p\s+|--password(?:=|\s+))\S+', r'\1<REDACTED>', s)
    # Nilai berbentuk token umum (Anthropic/OpenAI sk-, GitHub, GitLab, Slack, AWS) disaring di mana pun letaknya.
    s = re.sub(r'(?<![\w-])(?:sk-|gh[pousr]_|github_pat_|glpat-|xox[bp]-|AKIA)[\w-]{6,}',
               '<REDACTED>', s)
    # Nilai opsi rahasia berbentuk bebas (gh secret --body/-b, npm _authToken, aws secret_access_key, export VAR=) disaring, juga yang berkutip.
    s = re.sub(r'(?i)((?:--body|_authToken|secret_access_key)[\s=:]+|\bsecret\s+set\b[^;&|]*?\s-b\s*|'
               r'''\bexport\s+(?:-\w+\s+)*[A-Za-z_]\w*=)(?:"[^"]*"|'[^']*'|\S+)''', r'\1<REDACTED>', s)
    return re.sub(r'(?i)\b([A-Za-z_]*(?:TOKEN|KEY|SECRET|PASSWORD|PASSWD|_PAT|_PASS|PASSPHRASE|CREDENTIALS?)[A-Za-z_]*)=\S+', r'\1=<REDACTED>', s)
def catat(putusan, target):
    # Log tidak mengikuti symlink (link ter-track bisa menunjuk rc shell user), dibuat 0600, target jadi string JSON tanpa $ dan backtick mentah; gagal menulis tidak mengubah keputusan.
    try:
        # Direktori .claude berupa symlink atau yang realpath-nya keluar dari repo (link ter-track di branch kontributor) tidak ditulisi log.
        c = root + '.claude'
        if os.path.islink(c) or not os.path.realpath(c).startswith(os.path.realpath(top) + '/'):
            return
        t = json.dumps(' '.join(saring(target).split())[:120] or '-')
        t = t.replace('$', '\\u0024').replace('`', '\\u0060')
        buka = os.O_WRONLY | os.O_APPEND | os.O_CREAT | os.O_NOFOLLOW
        fd = os.open(root + '.claude/sdlc-hook.log', buka, 0o600)
        with os.fdopen(fd, 'a', encoding='utf-8') as fh:
            # Log lama bermode lebih longgar (versi sebelumnya membuatnya 0644) ikut dipersempit; filesystem tanpa chmod tetap ditulisi.
            try: os.fchmod(fd, 0o600)
            except OSError: pass
            fh.write('%s %s release-gate %s %s\n' % (datetime.datetime.now().astimezone().isoformat(timespec='seconds'), putusan, tool or '-', t))
    except Exception:
        pass
if tool not in ('Bash', 'Monitor'):
    sys.exit(0)
# shlex Python 3.7 tidak memecah pemisah yang menempel pada kata (cat a;./b): urai perintah salah tanpa galat, jadi ditahan.
if sys.version_info < (3, 8):
    catat('block', 'python<3.8')
    print('release-gate: butuh python3 3.8 ke atas untuk mengurai perintah shell - aksi ditahan; pembaruan python3 di PATH hook adalah langkah user - laporkan ke pemanggilmu (user bila kamu sesi utama).', file=sys.stderr); sys.exit(2)
cmd = ti.get('command', '')
# Pola lama atas seluruh string: dipakai bila perintah tak bisa diurai shlex (gagal-tertutup).
GITOPT = r'(?:\s+(?:-[cC]\s+\S+|--?[\w-]+(?:=\S+)?))*'
POLA = [(r'\bgit' + GITOPT + r'\s+push\b', 'git push'), (r'\bgh\s+pr\s+(create|merge)\b', 'gh pr create/merge'), (r'\bgh\s+release\b', 'gh release'), (r'\bgit' + GITOPT + r'\s+tag\s+(?!-l\b|--list\b|-n)', 'git tag <nama>'), (r'(^|[^\w-])deploy([^\w-]|$)', 'perintah deploy'), (r'\bgh\s[^;&|]*\bapi\s[^;&|]*/(pulls|releases|git/refs)\b', 'gh api pulls/releases/git/refs')]
DEPLOY = re.compile(r'(^|[^\w-])deploy([^\w-]|$)')
# pendaratan.py terbitkan menjalankan git push dan gh pr create/merge di dalam python, jadi dicari di seluruh string seperti pola push.
TERBIT = re.compile(r'(?<![\w-])pendaratan\.py\b[^;&|]*\bterbitkan\b')
# Memasang SDLC_RELEASE_APPROVAL di perintah (NAMA=nilai, export/env/declare, os.environ[...] = ..., "NAMA": di JSON --settings) melahirkan sesi claude atau spawn_child anak yang hook-nya membaca otorisasi warisan, jadi ditahan seperti push.
PASANG = re.compile(r'''(?<![\w$])(?<!\$\{)SDLC_RELEASE_APPROVAL['"\]}]{0,2}\s*(?:\+?=(?!=)|:(?![-?+]))|\$\{SDLC_RELEASE_APPROVAL:?=''')
DEKLARASI = {'export', 'declare', 'typeset', 'readonly', 'local'}
POLA += [(PASANG.pattern, 'pasang SDLC_RELEASE_APPROVAL'), (r'\b(?:export|declare|typeset|readonly|local)\b[^;&|]*(?<![\w$])SDLC_RELEASE_APPROVAL\b', 'pasang SDLC_RELEASE_APPROVAL')]
# Perintah baca: token 'deploy' di argumennya (nama berkas, pola grep) bukan tindakan deploy.
BACA = {'cat', 'less', 'more', 'head', 'tail', 'grep', 'egrep', 'fgrep', 'rg', 'ls', 'wc', 'file', 'stat', 'find', 'echo', 'printf', 'diff', 'sha256sum', 'tree', 'pwd'}
# Program yang mengeksekusi teks masukannya: pengecualian baca batal bila salah satunya ada di perintah.
SHELL = {'bash', 'sh', 'zsh', 'dash', 'ksh', 'fish', 'source', '.', 'eval', 'xargs', 'exec', 'parallel'}
KATA = {'if', 'then', 'else', 'elif', 'fi', 'do', 'done', 'while', 'until', 'for', 'case', 'esac', 'in', '!', '{', '}', 'time', 'select'}
GIT_OPSI_BERNILAI = {'-C', '-c', '--git-dir', '--work-tree', '--namespace', '--config-env'}
GH_OPSI_BERNILAI = {'-R', '--repo', '--hostname'}
TAG_NILAI = {'-m', '--message', '-F', '--file', '-u', '--local-user', '--cleanup', '--sort', '--format', '--points-at', '--trailer'}
TAG_OPSIONAL = {'--contains', '--no-contains', '--merged', '--no-merged'}
TAG_DAFTAR = {'-l', '--list', '-n', '--contains', '--no-contains', '--merged', '--no-merged', '--points-at', '-v', '--verify'}
TAG_UBAH = {'-a', '--annotate', '-s', '--sign', '-u', '--local-user', '-f', '--force', '-d', '--delete', '-m', '--message', '-F', '--file', '-e', '--edit', '--trailer', '--create-reflog'}
TAG_PANJANG = sorted(TAG_NILAI | TAG_OPSIONAL | TAG_DAFTAR | TAG_UBAH | {'--no-sign', '--no-edit', '--column', '--no-column', '--color', '--ignore-case', '--omit-empty'})
# Substitusi perintah dan interpreter bisa menyembunyikan git tag di dalam teks berkutip: pola tag seluruh-string ikut dipakai bila salah satunya ada.
SEMBUNYI = re.compile(r'\$\(|`|<\(|>\(|\b(python[0-9.]*|node|perl|ruby|php|deno|bun|osascript)\b[^;&|]*\s-[ceE]\b')
def bagi(c):
    # Sambungan baris dilebur; baris baru, backtick, $(, <(, dan >( jadi pemisah perintah; '#' tidak dibuang sebagai komentar (gagal-tertutup).
    c = c.replace('\r', '\n').replace('\\\n', ' ').replace('$(', ' ; ').replace('<(', ' ; ').replace('>(', ' ; ').replace('`', ' ; ').replace('\n', ' ; ')
    lx = shlex.shlex(c, posix=True, punctuation_chars=';&|()<>'); lx.whitespace_split = True; lx.commenters = ''
    segs, cur = [], []
    for t in lx:
        if t and set(t) <= set(';&|()'):
            if cur: segs.append(cur); cur = []
        else:
            cur.append(t)
    if cur: segs.append(cur)
    return segs
def tag_buat(rest):
    # git tag membuat/menghapus/memindah tag kecuali mode daftar murni: opsi bernilai dilangkahi, --sort/--format tidak memaksa mode daftar.
    pos, opsi, j = [], [], 0
    while j < len(rest):
        x = rest[j]
        if x == '--':
            pos += rest[j + 1:]; break
        if x.startswith('-'):
            k = x.split('=', 1)[0] if x.startswith('--') else x[:2]
            if k.startswith('--') and k not in TAG_PANJANG:
                # git menerima singkatan opsi panjang; singkatan ambigu atau tak dikenal dihitung mengubah (gagal-tertutup).
                cocok = [o for o in TAG_PANJANG if o.startswith(k)]
                k = cocok[0] if len(cocok) == 1 else '--annotate'
            opsi.append(k)
            # Nilai opsi terpisah (bukan '--opsi=nilai' atau '-mNILAI') dilangkahi, juga untuk singkatan opsi panjang.
            j += 2 if '=' not in x and (x.startswith('--') or len(x) == 2) and (k in TAG_NILAI or (k in TAG_OPSIONAL and j + 1 < len(rest) and not rest[j + 1].startswith('-'))) else 1
            continue
        pos.append(x); j += 1
    return any(o in TAG_UBAH for o in opsi) or (bool(pos) and not any(o in TAG_DAFTAR for o in opsi))
def git_gh(s):
    # git/gh dicari di posisi mana pun segmen: pembungkus berops (timeout, nice -n, sudo -E, env -u, xargs) tidak menyembunyikannya.
    hit = []
    for i, x in enumerate(s):
        b = os.path.basename(x)
        if b == 'git':
            j = i + 1
            while j < len(s) and s[j].startswith('-'):
                if re.search(r'(?i)alias\.', s[j]) or (s[j] in ('-c', '--config-env') and j + 1 < len(s) and re.match(r'(?i)alias\.', s[j + 1])):
                    hit.append('git alias')
                j += 2 if s[j] in GIT_OPSI_BERNILAI else 1
            sub, rest = (s[j] if j < len(s) else ''), s[j + 1:]
            if sub == 'push' or (sub == 'subtree' and 'push' in rest):
                hit.append('git push')
            # Alias git diblokir hanya bila nama atau nilainya memuat kata bergate (push, tag, pr, release); 'git config alias.st status' murni baca.
            if sub == 'config' and any(re.match(r'(?i)alias\.', y) for y in rest) and any(re.search(r'(?i)\b(push|tag)\b', y) or re.search(r'(?i)(^|[^\w-])(pr|release)([^\w-]|$)', y) for y in rest):
                hit.append('git alias')
            if sub == 'tag' and tag_buat(rest):
                hit.append('git tag <nama>')
        elif b == 'gh':
            j, kata = i + 1, []
            while j < len(s) and len(kata) < 2:
                if s[j] in GH_OPSI_BERNILAI:
                    j += 2
                elif s[j].startswith('-'):
                    j += 1
                else:
                    kata.append(s[j]); j += 1
            if kata[:1] == ['release']:
                hit.append('gh release')
            if kata[:1] == ['pr'] and kata[1:2] and kata[1] in ('create', 'merge', 'new'):
                hit.append('gh pr create/merge')
            if kata[:1] == ['api'] and gh_api(s[s.index('api', i + 1) + 1:]):
                hit.append('gh api pulls/releases/git/refs')
    return hit
GH_API_NILAI = {'--method', '--field', '--raw-field', '--input', '--header', '--jq', '--template',
                '--cache', '--preview', '--hostname'}
def gh_api(rest):
    # gh api ke /pulls, /releases, /git/refs dengan metode selain GET/HEAD; tanpa -X/--method gh memakai POST bila ada field atau --input.
    metode, isi, ujung, j = '', False, [], 0
    while j < len(rest):
        x = rest[j]; j += 1
        # Klaster opsi pendek gaya pflag (-iX PUT, -iXPUT, -if a=b): huruf bernilai pertama mengambil sisa klaster, atau token berikutnya bila sisa itu kosong.
        m = re.match(r'-([A-Za-z]*?)([XfFHqtp])(.*)', x, re.S)
        if x.startswith('--'):
            k, sama, v = x.partition('=')
            if k not in GH_API_NILAI:
                continue
            if not sama:
                v, j = (rest[j] if j < len(rest) else ''), j + 1
        elif m:
            k, v = '-' + m.group(2), m.group(3)
            v = v[1:] if v[:1] == '=' and len(v) > 1 else v
            if not v:
                v, j = (rest[j] if j < len(rest) else ''), j + 1
        else:
            if not x.startswith('-'):
                ujung.append(x)
            continue
        if k in ('-X', '--method'):
            metode = v
        elif k in ('-f', '-F', '--field', '--raw-field', '--input'):
            isi = True
    tulis = (metode or ('POST' if isi else 'GET')).upper() not in ('GET', 'HEAD')
    return tulis and any(re.search(r'(^|/)(pulls|releases|git/refs)(/|\?|$)', u) for u in ujung)
GIT_AMAN = {'commit', 'log', 'show', 'diff', 'status', 'add', 'blame', 'branch', 'checkout', 'switch', 'restore', 'rev-parse', 'ls-files'}
def git_aman(seg):
    # git baca/commit tanpa -c, tanpa prefiks env, dan tanpa opsi yang menjalankan program: token deploy di argumennya (pesan commit, pola log) bukan tindakan deploy.
    if not seg or os.path.basename(seg[0]) != 'git': return False
    j = 1
    while j < len(seg) and seg[j].startswith('-'):
        if seg[j] in ('-c', '--config-env') or seg[j].startswith(('-c', '--config-env')): return False
        j += 2 if seg[j] in GIT_OPSI_BERNILAI else 1
    return j < len(seg) and seg[j] in GIT_AMAN and not any(x in ('--exec', '-x', '--ext-diff', '--textconv', '-e') or x.startswith(('--exec=', '--ext-diff')) for x in seg[j + 1:])
def prog_i(seg):
    i = 0
    while i < len(seg) and (re.match(r'^[A-Za-z_][A-Za-z0-9_]*=', seg[i]) or seg[i] in KATA):
        i += 1
    return i
def prog(seg):
    i = prog_i(seg)
    return os.path.basename(seg[i]) if i < len(seg) else ''
def nilai(c, dalam=0):
    tanda = bagi(c)
    segs = [[pulih(x) for x in sg] for sg in tanda]
    progs = [prog(sg) for sg in segs]
    ada_shell = any(p in SHELL for p in progs) or any(os.path.basename(x) in SHELL - {'.', 'source'} for sg in segs for x in sg)
    # Pengecualian root hanya di perintah tanpa shell (program segmen, atau kata shell di argumen program di luar LOKAL/BACA seperti sudo xargs; exec sebagai argumen bukan shell), untuk argumen program lokal atau program di bawah root.
    kecuali = not any(prog(t) in SHELL for t in tanda) and not any(os.path.basename(x) in SHELL - {'.', 'source', 'exec'} for t in tanda if prog(t) not in LOKAL | BACA for x in t)
    hit = []
    for sg, t, p in zip(segs, tanda, progs):
        hit += git_gh(sg)
        pi = prog_i(t)
        ekor = [ekor_akar(y) if kecuali and (p in LOKAL or n == pi) else None for n, y in enumerate(t)]
        # Program baca yang diberi opsi penjalan program (find -exec, rg --pre, grep -O) atau yang keluarannya ditulis ke berkas (printf 'deploy' > run.sh) bukan pembaca lagi.
        tulis = any(set(x) <= set('<>&') and '>' in x for x in sg)
        baca = p in BACA and not tulis and not any(x in ('-exec', '-execdir', '-ok', '-okdir', '-delete', '--pre', '-O') or x.startswith(('--pre=', '--open-files-in-pager', '-O')) for x in sg)
        if (not (baca or git_aman(sg)) or ada_shell) and any(DEPLOY.search(x if e is None else e) for x, e in zip(sg, ekor)):
            hit.append('perintah deploy')
        # Prefiks NAMA=nilai selalu memasang env programnya; di argumen, hanya program non-baca, git selain baca/commit, atau perintah bershell yang dihitung memasang.
        i0 = prog_i(sg)
        if any(PASANG.match(x) for x in sg[:i0]) or ((not (baca or git_aman(sg)) or ada_shell) and (any(PASANG.search(x) for x in sg[i0:]) or ('SDLC_RELEASE_APPROVAL' in sg and any(os.path.basename(x) in DEKLARASI for x in sg)))):
            hit.append('pasang SDLC_RELEASE_APPROVAL')
        # Teks berspasi di argumen program non-baca (bash -c, watch, ssh, su -c) dan teks yang memuat substitusi diurai ulang; pesan commit git dan teks echo biasa tidak.
        if dalam < 3:
            for x, e in zip(sg, ekor):
                if e is None and re.search(r'\s|;', x) and (ada_shell or (not baca and p not in ('git', 'gh')) or ' ; ' in x):
                    hit += nilai(x, dalam + 1)
    return hit
# Push, PR, dan release juga dicari lewat pola seluruh-string seperti versi sebelumnya: gate ini tidak boleh lebih longgar dari pola lama (pesan commit yang menyebut 'git push' ikut kena).
hit = [nama for pola, nama in POLA[:3] if re.search(pola, cmd)] + (['pendaratan.py terbitkan'] if TERBIT.search(cmd) else [])
if SEMBUNYI.search(cmd):
    hit += [nama for pola, nama in POLA[3:4] + POLA[-2:] if re.search(pola, cmd)]
try:
    hit = sorted(set(hit + nilai(tandai(cmd))))
except ValueError:
    hit = sorted(set(hit + [nama for pola, nama in POLA if re.search(pola, AWAL_CD.sub('', cmd, count=1) if AWAL_CD and nama == 'perintah deploy' else cmd)]))
if not hit:
    # Allow tanpa teks perintah: nama program per segmen tak bisa diambil andal (label case, elemen array, baris polos ikut terbaca sebagai program), jadi hanya nama tool.
    catat('allow', '-'); sys.exit(0)
# Otorisasi bernama: env itu ter-export di sesi yang melahirkan hook, jadi terbaca dari os.environ proses ini.
siapa = os.environ.get('SDLC_RELEASE_APPROVAL', '').strip()
if siapa:
    catat('allow', 'otorisasi:' + siapa + ':' + ','.join(hit)); sys.exit(0)
catat('block', ','.join(hit) + '::' + cmd)
print(f'release-gate: {",".join(hit)} ditahan: PR, push, tag, deploy, dan pemasangan SDLC_RELEASE_APPROVAL adalah gate manusia. Yang membukanya hanya env SDLC_RELEASE_APPROVAL=<nama> yang di-export release manager bernama sebelum sesi dibuka; prefiks env di string perintah tidak dibaca hook ini. Agent tidak memasang env itu dengan cara apa pun: hentikan langkah ini dan laporkan perintahnya ke pemanggilmu (user bila kamu sesi utama).', file=sys.stderr)
sys.exit(2)
PY
[ -n "$SCRIPT" ] || { echo 'release-gate: badan pemeriksa tak terbaca (heredoc gagal, mis. TMPDIR penuh) - aksi ditahan; laporkan ke pemanggilmu (user bila kamu sesi utama).' >&2; exit 2; }
printf '%s' "$IN" | python3 -I -c "$SCRIPT" "$ROOT" "$TOP" "$PROJ"
