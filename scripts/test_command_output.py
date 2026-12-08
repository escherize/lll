"""Commands return their output; one renderer writes it (LLL-683).

A command builds an output.Output (data for stdout, notices for stderr) and
returns it; main's render is the one place that writes a command's outcome,
and it decides the streams: data to stdout, notices to stderr, and under
--json or --env the data alone. Commands that printed for themselves drifted
one by one (the 1.0 fleet: notices on stdout, --env on stderr, "Error:" for
nothing to do), and each fix was a patch on one verb.

This test keeps it that way. In every non-test .lis file under src/ it finds
every fmt.Print*, fmt.Fprint*, log.Print*/Fatal*/Panic*, os.NewFile,
syscall.Write/Syscall, os.Stdout and os.Stderr outside comments and string
literals, and fails on any not inside a function ALLOW names. CALLERS then
says who may call each allowed writer, so a verb cannot borrow one. A helper in another module that prints is the same
bypass as a verb that prints, so the scan is not limited to src/commands.
ALLOW is {(path, fn): reason} for output that cannot wait for a return value:
a stream that runs until interrupted, progress of a long run, an interactive
prompt that needs its answer first, a child process whose output passes
straight through, and the renderer itself. An entry that no longer writes
fails too, so the list only shrinks.

SERVER is the board: src/serve is the HTTP server 'lll up' runs, and its
lines are the server's log, not a command's output.
"""
from pathlib import Path
import re
import unittest

ROOT = Path(__file__).resolve().parents[1]

WRITES = re.compile(
    r'\bfmt\.(?:Print|Println|Printf|Fprint|Fprintln|Fprintf)\s*\('
    r'|\blog\.(?:Print|Fatal|Panic)\w*\s*\('
    r'|\bos\.NewFile\s*\('
    r'|\bos\.(?:OpenFile|Create)\s*\('
    r'|\bsyscall\.(?:Write|Syscall\w*|RawSyscall\w*)\s*\('
    r'|\bos\.(?:Stdout|Stderr)\b'
)

SERVER = {'src/serve': 'the board server: its lines are the server log of a running lll up'}
# Indented too: a method in an impl is its own function, not part of the
# top-level fn above it.
FN = re.compile(r'^[ \t]*(?:pub )?fn (\w+)', re.M)

ALLOW: dict[tuple[str, str], str] = {
    ('src/main.lis', 'render'): 'the renderer: the one place a command outcome is written',
    ('src/main.lis', 'write'): 'the renderer: writes an Output\'s parts to their streams',
    ('src/pb/client.lis', 'learned'): 'the board check (LLL-925) runs inside any request, before a command has an Output; a failed write of a learned board id says so once',
    ('src/commands/watch_log.lis', 'watch_log'): 'lll watch: the stream announces readiness and its starting cursor on stderr before the first event',
    ('src/commands/watch_log.lis', 'drain_log'): 'lll watch: an event stream that runs until interrupted',
    ('src/commands/watch.lis', 'run_issue_watch'): 'lll issue watch: an event stream that runs until interrupted or --until',
    ('src/commands/watch.lis', 'watch_ready'): 'lll watch --ready: an event stream that runs until interrupted',
    ('src/commands/up.lis', 'up_run'): 'lll up: the boot banner is on screen while the server it starts keeps running',
    ('src/commands/new.lis', 'new_board'): 'lll new: boot banner lines before it becomes lll up',
    ('src/commands/up_team.lis', 'ensure_team'): 'lll up: boot banner line',
    ('src/commands/up_team.lis', 'resolve_team'): 'lll up: boot banner line',
    ('src/commands/up_team.lis', 'board_identity'): 'lll up: boot banner lines',
    ('src/commands/up_team.lis', 'ask_team'): 'lll up: interactive team key prompt',
    ('src/commands/up_team.lis', 'save_team'): 'lll up: boot banner line',
    ('src/commands/demo.lis', 'seed_demo'): 'lll up --demo: boot banner lines',
    ('src/commands/demo.lis', 'point_cli_at_demo'): 'lll up --demo: boot banner lines',
    ('src/commands/delete.lis', 'confirmed'): 'interactive [y/N] prompt before a delete',
    ('src/commands/agent_gate.lis', 'confirm_admin'): 'interactive [y/N] prompt before an admin command runs (LLL-910)',
    ('src/commands/project_cascade.lis', 'cascade_confirm'): 'interactive cascade confirmation before reading terminal input; stderr preserves JSON stdout',
    ('src/commands/bot_lifecycle.lis', 'confirm_bot_remove'): 'interactive removal confirmation must be visible before reading terminal input; stderr preserves JSON stdout',
    ('src/commands/login.lis', 'ask_email'): 'interactive email prompt',
    ('src/commands/issue_write.lis', 'pr_cmd'): 'lll issue pr: gh pr create output passes straight through',
    ('src/commands/issue_next_wait.lis', 'next_wait_notice'): 'lll issue next --wait: says it is waiting before it blocks, for up to the whole wait',
    ('src/commands/import.lis', 'gh_issue_list'): 'lll import github: gh issue list stderr passes straight through',
    ('src/commands/import.lis', 'progress'): 'lll import github: one line per created issue as it lands, so a long import shows progress',
    ('src/secret/secret.lis', 'prompted'): 'interactive password prompt, written before the answer is read',
    ('src/secret/secret.lis', 'hidden_line'): 'interactive password prompt without echo',
    ('src/realtime/realtime.lis', 'reconnect'): 'reconnect notices on stderr while a watch stream or the board runs',
    ('src/commands/upgrade.lis', 'run_upgrade'): 'lll upgrade: notes before Homebrew runs, then its output passes through',
    ('src/commands/member_invite.lis', 'member_passes'): 'lll member passes: opens the private 0600 handoff file at --out, a file and not a stream',
    ('src/commands/auto_update.lis', 'take_lock'): 'auto-update (LLL-721): creates the 0600 lock file beside the config, a file and not a stream',
    ('src/commands/auto_update.lis', 'spawn_detached'): 'auto-update (LLL-721): opens auto-update.log for the detached brew upgrade, a file and not a stream',
}


# Who may call each ALLOW function: all of src/commands is one package, so
# without this any verb could call import's progress() or the delete prompt
# and write into its own --json. Keyed like ALLOW; values are the functions
# (path, fn) that may name it, by call or as a value.
CALLERS: dict[tuple[str, str], set[tuple[str, str]]] = {
    ('src/commands/agent_gate.lis', 'confirm_admin'): {('src/commands/agent_gate.lis', 'agent_gate')},
    ('src/commands/project_cascade.lis', 'cascade_confirm'): {('src/commands/project_cascade.lis', 'project_cascade')},
    ('src/commands/bot_lifecycle.lis', 'confirm_bot_remove'): {('src/commands/bot_lifecycle.lis', 'bot_remove_owned')},
    ('src/commands/issue_next_wait.lis', 'next_wait_notice'): {('src/commands/issue_next_wait.lis', 'issue_next_waiting')},
    ('src/main.lis', 'render'): {('src/main.lis', 'main')},
    ('src/main.lis', 'write'): {('src/main.lis', 'render')},
    ('src/pb/client.lis', 'learned'): {('src/pb/client.lis', 'board_refusal'), ('src/pb/client.lis', 'login_refusal')},
    ('src/commands/watch_log.lis', 'watch_log'): {('src/commands/watch.lis', 'watch_stream')},
    ('src/commands/watch_log.lis', 'drain_log'): {('src/commands/watch_log.lis', 'watch_log')},
    ('src/commands/watch.lis', 'run_issue_watch'): {('src/commands/watch.lis', 'issue_watch')},
    ('src/commands/watch.lis', 'watch_ready'): {('src/commands/watch.lis', 'watch_stream')},
    ('src/commands/up.lis', 'up_run'): {('src/commands/up.lis', 'up'), ('src/commands/new.lis', 'new_board')},
    ('src/commands/new.lis', 'new_board'): {('src/commands/new.lis', 'new_command')},
    ('src/commands/up_team.lis', 'ensure_team'): {('src/commands/up.lis', 'up_run')},
    ('src/commands/up_team.lis', 'resolve_team'): {('src/commands/up_team.lis', 'ensure_team')},
    ('src/commands/up_team.lis', 'board_identity'): {('src/commands/up.lis', 'up_run')},
    ('src/commands/up_team.lis', 'ask_team'): {('src/commands/up_team.lis', 'ensure_team')},
    ('src/commands/up_team.lis', 'save_team'): {('src/commands/up_team.lis', 'ensure_team')},
    ('src/commands/demo.lis', 'seed_demo'): {('src/commands/up.lis', 'up_run')},
    ('src/commands/demo.lis', 'point_cli_at_demo'): {('src/commands/demo.lis', 'seed_demo')},
    ('src/commands/delete.lis', 'confirmed'): {
        ('src/commands/delete.lis', 'confirmed_on_terminal'),
        ('src/commands/doc.lis', 'doc_delete'),
        ('src/commands/issue_write.lis', 'delete_issue'),
    },
    ('src/commands/login.lis', 'ask_email'): {('src/commands/login.lis', 'login')},
    ('src/commands/issue_write.lis', 'pr_cmd'): {('src/commands/issue.lis', 'issue_commands')},
    ('src/commands/import.lis', 'gh_issue_list'): {('src/commands/import.lis', 'import_github')},
    ('src/commands/import.lis', 'progress'): {('src/commands/import.lis', 'import_github')},
    ('src/secret/secret.lis', 'prompted'): {('src/secret/secret.lis', 'read_from'), ('src/secret/secret.lis', 'confirm_from')},
    ('src/secret/secret.lis', 'hidden_line'): {('src/secret/secret.lis', 'prompted')},
    ('src/realtime/realtime.lis', 'reconnect'): {('src/realtime/realtime.lis', 'start')},
    ('src/commands/upgrade.lis', 'run_upgrade'): {('src/commands/upgrade.lis', 'upgrade')},
    ('src/commands/member_invite.lis', 'member_passes'): {('src/commands/member.lis', 'member_commands')},
    ('src/commands/auto_update.lis', 'take_lock'): {('src/commands/auto_update.lis', 'start_auto_update')},
    ('src/commands/auto_update.lis', 'spawn_detached'): {('src/commands/auto_update.lis', 'start_auto_update')},
}


def module_of(rel):
    parts = rel.split('/')
    return parts[1] if len(parts) > 2 else 'main'


def enclosing(code, pos):
    fn = ''
    for m in FN.finditer(code):
        if m.start() > pos:
            break
        fn = m.group(1)
    return fn


def foreign_calls(files):
    """[(rel, line, caller, writer)] for every place `files` ({rel: source},
    tests excluded) names an ALLOW function from outside its CALLERS: by its
    bare name in its own module, as module.fn elsewhere."""
    found = []
    for rel, source in files.items():
        code = code_only(source)
        for (path, fn), callers in CALLERS.items():
            mod = module_of(path)
            pattern = r'(?<![\w.])' + fn + r'\b' if module_of(rel) == mod else r'\b' + mod + r'\.' + fn + r'\b'
            for m in re.finditer(pattern, code):
                if code[max(0, m.start() - 3):m.start()] == 'fn ':
                    continue
                caller = (rel, enclosing(code, m.start()))
                if caller not in callers:
                    found.append((rel, code.count('\n', 0, m.start()) + 1, caller[1], fn))
    return found


def code_only(source):
    """Source with `//` comments and the literal text of strings blanked,
    offsets and line numbers kept. Strings may span lines; r"..." takes no
    escapes; the `{...}` of an f"..." string is code and stays, so a call
    hidden in an interpolation is still seen ({{ is a literal brace)."""
    out = list(source)
    n = len(source)

    def blank(k):
        if out[k] != '\n':
            out[k] = ' '

    def word_before(k):
        return k > 0 and (source[k - 1].isalnum() or source[k - 1] == '_')

    def code(i, closing):
        """Scan code from i; stop after the `}` that closes an interpolation
        when `closing`, else at the end. Returns the index after the stop."""
        depth = 0
        while i < n:
            c = source[i]
            if source.startswith('//', i):
                while i < n and source[i] != '\n':
                    blank(i)
                    i += 1
            elif c == '"':
                prefix = source[i - 1] if i > 0 and not word_before(i - 1) else ''
                i = string(i, raw=prefix == 'r', fmt=prefix == 'f')
            elif c == '{':
                depth += 1
                i += 1
            elif c == '}':
                if closing and depth == 0:
                    return i + 1
                depth -= 1
                i += 1
            else:
                i += 1
        return i

    def string(i, raw, fmt):
        i += 1
        while i < n and source[i] != '"':
            if source[i] == '\\' and not raw:
                blank(i)
                if i + 1 < n:
                    blank(i + 1)
                i += 2
            elif fmt and source.startswith('{{', i):
                blank(i)
                blank(i + 1)
                i += 2
            elif fmt and source[i] == '{':
                i = code(i + 1, closing=True)
            else:
                blank(i)
                i += 1
        return i + 1

    code(0, closing=False)
    return ''.join(out)


# A path that names a standard stream, as a string literal: opening it
# writes past the renderer as surely as os.Stdout does.
STREAM_PATH = re.compile(r'"/dev/(?:stdout|stderr|fd/)')


def writes(rel, source):
    """[(rel, line, fn, call)] for every direct write in `source`; `fn` is the
    top-level function it sits in ("" for none)."""
    code = code_only(source)
    starts = [(m.start(), m.group(1)) for m in FN.finditer(code)]
    found = []
    hits = [(m.start(), m.group(0).rstrip('( ')) for m in WRITES.finditer(code)]
    hits += [(m.start(), m.group(0)[1:]) for m in STREAM_PATH.finditer(source) if code[m.start()] == '"']
    for at_hit, call in sorted(hits):
        fn = ''
        for at, name in starts:
            if at > at_hit:
                break
            fn = name
        found.append((rel, code.count('\n', 0, at_hit) + 1, fn, call))
    return found


def sources():
    for path in sorted((ROOT / 'src').rglob('*.lis')):
        rel = path.relative_to(ROOT).as_posix()
        if path.name.endswith('.test.lis') or any(rel.startswith(d + '/') for d in SERVER):
            continue
        yield path


def all_writes():
    found = []
    for path in sources():
        found += writes(path.relative_to(ROOT).as_posix(), path.read_text(encoding='utf-8'))
    return found


class CommandOutputTest(unittest.TestCase):
    def test_commands_return_output_instead_of_printing(self):
        stray = [w for w in all_writes() if (w[0], w[2]) not in ALLOW]
        self.assertEqual(
            stray, [],
            'a command writes stdout/stderr itself (LLL-683); return an output.Output '
            '(output.line, .notice, json_value, ...) and let main render it, or add an '
            'ALLOW entry that says why it cannot wait:\n'
            + '\n'.join(f'  {rel}:{line}: {call} in fn {fn}' for rel, line, fn, call in stray),
        )

    def test_every_allowed_function_still_writes(self):
        writers = {(rel, fn) for rel, _, fn, _ in all_writes()}
        stale = sorted(set(ALLOW) - writers)
        self.assertEqual(stale, [], 'ALLOW entries that no longer write; remove them: ' + repr(stale))

    def test_allowed_writers_are_called_only_by_their_callers(self):
        files = {}
        for path in sorted((ROOT / 'src').rglob('*.lis')):
            if not path.name.endswith('.test.lis'):
                files[path.relative_to(ROOT).as_posix()] = path.read_text(encoding='utf-8')
        found = foreign_calls(files)
        self.assertEqual(
            found, [],
            'an allowed writer is called from somewhere CALLERS does not list; a verb that '
            'calls it writes past the renderer:\n'
            + '\n'.join(f'  {rel}:{line}: {fn} calls {w}' for rel, line, fn, w in found),
        )
        self.assertEqual(set(CALLERS), set(ALLOW), 'CALLERS and ALLOW must name the same functions')

    def test_the_caller_check_catches_a_borrowed_writer(self):
        # A review bypass (LLL-683): whoami calling import's progress line.
        planted = {'src/commands/whoami.lis': 'pub fn whoami() {\n  progress("x")\n}\n'}
        self.assertEqual(foreign_calls(planted), [('src/commands/whoami.lis', 2, 'whoami', 'progress')])
        # From another module it is reached as realtime.reconnect.
        planted = {'src/display/display.lis': 'fn x() {\n  realtime.reconnect(a)\n}\n'}
        self.assertEqual(foreign_calls(planted), [('src/display/display.lis', 2, 'x', 'reconnect')])
        # A name in a string or comment is not a call; the listed caller may call.
        self.assertEqual(foreign_calls({'src/commands/x.lis': 'fn a() {\n  out("progress(") // progress(\n}\n'}), [])
        self.assertEqual(foreign_calls({'src/commands/import.lis': 'fn import_github() {\n  progress("x")\n}\n'}), [])

    def test_the_scanner_catches_what_it_hunts(self):
        planted = '''fn a() {
  fmt.Println("x")
  // fmt.Println("prose, not a call")
  let _ = fmt.Fprintln(os.Stderr, "y")
}
pub fn b() -> int {
  foo("http://h", os.Stdout)
}
'''
        self.assertEqual(
            [(line, fn, call) for _, line, fn, call in writes('src/commands/x.lis', planted)],
            [(2, 'a', 'fmt.Println'), (4, 'a', 'fmt.Fprintln'), (4, 'a', 'os.Stderr'), (7, 'b', 'os.Stdout')],
        )
        # The bypasses a review found (LLL-683): the log package, a file
        # opened on fd 1, and a printing helper outside src/commands.
        self.assertEqual([c for *_, c in writes('src/commands/x.lis', 'fn a() {\n  log.Println("x")\n}\n')], ['log.Println'])
        self.assertEqual([c for *_, c in writes('src/commands/x.lis', 'fn a() {\n  log.Fatalf("%s", x)\n}\n')], ['log.Fatalf'])
        self.assertEqual([c for *_, c in writes('src/commands/x.lis', 'fn a() {\n  os.NewFile(1, "out").WriteString("x")\n}\n')], ['os.NewFile'])
        self.assertEqual([c for *_, c in writes('src/commands/x.lis', 'fn a() {\n  syscall.Write(1, b)\n}\n')], ['syscall.Write'])
        self.assertEqual([c for *_, c in writes('src/commands/x.lis', 'fn a() {\n  "fmt.Println(" + "x"\n}\n')], [])
        # Bypasses from the last review (LLL-683): a call inside an f-string
        # interpolation, a method after an allowed fn, a stream opened by path.
        self.assertEqual([c for *_, c in writes('src/commands/x.lis', 'fn a() {\n  let _ = f"{fmt.Println(msg)}"\n}\n')], ['fmt.Println'])
        self.assertEqual([c for *_, c in writes('src/commands/x.lis', 'fn a() {\n  let _ = f"{x.get("k")} {fmt.Print(y)} {{fmt.Println(z)}}"\n}\n')], ['fmt.Print'])
        shout = 'fn progress(line: string) {\n  fmt.Println(line)\n}\nimpl Shout {\n  pub fn say(self) {\n    fmt.Println("x")\n  }\n}\n'
        self.assertEqual([(fn, c) for _, _, fn, c in writes('src/commands/import.lis', shout)], [('progress', 'fmt.Println'), ('say', 'fmt.Println')])
        opened = 'fn a() {\n  let f = os.OpenFile("/dev/stdout", 1, 0)\n}\nfn b() {\n  let p = "/dev/fd/1"\n}\n'
        self.assertEqual([(fn, c) for _, _, fn, c in writes('src/commands/x.lis', opened)], [('a', 'os.OpenFile'), ('a', '/dev/stdout'), ('b', '/dev/fd/')])
        self.assertIn(ROOT / 'src' / 'display' / 'display.lis', list(sources()))
        self.assertNotIn(ROOT / 'src' / 'serve' / 'serve.lis', list(sources()))


if __name__ == '__main__':
    unittest.main()
