#!/usr/bin/env python3
"""Producer-owned review evidence. Local provenance, not a signed attestation."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shlex
import subprocess
import sys
import time
import uuid


# The largest wall-clock step back that begin absorbs (the same 1 s as the tolerance in
# measurement/claude-measure.py, which does not share this constant).
CLOCK_STEP_NS = 10**9


def git(*args, allow_empty=False):
    result = subprocess.run(['git', *args], capture_output=True, text=True)
    if result.returncode and not (allow_empty and result.returncode == 1):
        # Ref/operation diagnostics, never remote values or command arguments.
        raise ValueError('git operation failed: ' + args[0])
    return result.stdout.strip()


def ancestor(old, new):
    result = subprocess.run(['git', 'merge-base', '--is-ancestor', old, new],
                            capture_output=True)
    if result.returncode:
        raise ValueError('previous review HEAD is not a readable ancestor')


def digest(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


# Evidence files are UTF-8. That covers the Path text reads in this file:
# evidence JSON (load), the integrated report (inspect; its title contains
# U+2014), and task results (finish). python3 -I ignores PYTHONUTF8, so the
# locale encoding must not decode those files. git stdout (subprocess
# text=True) stays on the locale decoder; those payloads are ASCII identifiers.
def load(path):
    return json.loads(Path(path).read_text(encoding='utf-8'))


def load_with_digest(path):
    raw = Path(path).read_bytes()
    return json.loads(raw.decode('utf-8')), hashlib.sha256(raw).hexdigest()


def write(path, value):
    target = Path(path)
    target.parent.mkdir(parents=True, exist_ok=True)
    tmp = target.with_name(target.name + '.' + uuid.uuid4().hex)
    try:
        # ensure_ascii=False would follow the locale without an explicit encoding,
        # and the UTF-8 reads above would not round-trip.
        tmp.write_text(json.dumps(value, ensure_ascii=False, indent=2) + '\n',
                       encoding='utf-8')
        tmp.chmod(0o600)
        os.replace(tmp, target)
    finally:
        tmp.unlink(missing_ok=True)


# Trailing aggregation markers emitted by multi-agent-report.sh (escaped to keep ASCII).
TYPED_SUMMARY_HEADING = '## \u578b\u4ed8\u304d\u5224\u5b9a\u306e\u96c6\u8a08'
TYPED_SUMMARY_HEADER = (
    '| \u89b3\u70b9 | Critical | Warning | Suggestion | Info '
    '| \u3046\u3061\u964d\u683c | \u3046\u3061\u4f4e\u4fe1\u983c |'
)


def subject(base, output=None, require_clean=True, include_diff=True):
    root = git('rev-parse', '--show-toplevel')
    branch = git('branch', '--show-current')
    if not branch:
        raise ValueError('review evidence requires a branch')
    if require_clean:
        if not output or Path(output).resolve() == Path(root).resolve():
            raise ValueError('output directory must not be the repository root')
        # Only ignored/external output is clean; tracked changes must never be excluded.
        status = git('-C', root, 'status', '--porcelain', '--untracked-files=all', '--', ':(top)**')
        if status:
            raise ValueError('review evidence requires a clean worktree; commit changes and gitignore the output directory or use an external --output-dir')
    diff_hash = ''
    if include_diff:
        diff_hash = hashlib.sha256(subprocess.check_output(
            ['git', 'diff', '--binary', base + '...HEAD'])).hexdigest()
    return dict(root=root, branch=branch, head=git('rev-parse', 'HEAD'),
                base_ref=base, base=git('rev-parse', '--verify', base + '^{commit}'),
                remotes=git('config', '--get-regexp', r'^remote\..*\.(url|pushurl)$', allow_empty=True),
                diff=diff_hash)


def resolve_base_ref(base_name):
    """Mirror adapter-common-git.sh:resolve_base_branch_ref for freshness parity."""
    local_res = subprocess.run(
        ['git', 'rev-parse', '--verify', '--quiet', 'refs/heads/' + base_name],
        capture_output=True, text=True)
    origin_res = subprocess.run(
        ['git', 'rev-parse', '--verify', '--quiet', 'refs/remotes/origin/' + base_name],
        capture_output=True, text=True)
    if local_res.returncode == 0:
        local_sha = local_res.stdout.strip()
        if origin_res.returncode == 0:
            origin_sha = origin_res.stdout.strip()
            if local_sha != origin_sha and is_ancestor_commit(local_sha, origin_sha):
                return 'origin/' + base_name
        return base_name
    if origin_res.returncode == 0:
        return 'origin/' + base_name
    return base_name


def has_trailing_nonblock_marker(text):
    """Detect real <!-- CRITICAL_NONBLOCK --> emitted after the summary heading, ignoring fenced code."""
    lines = text.splitlines()
    heading_idx = -1
    for idx, line in enumerate(lines):
        if line == TYPED_SUMMARY_HEADING:
            heading_idx = idx
    tail = lines[heading_idx + 1:] if heading_idx >= 0 else lines
    fence_char = ''
    fence_len = 0
    for line in tail:
        stripped = line.lstrip(' ')
        if len(line) - len(stripped) <= 3:
            m = re.match(r'^(`{3,}|~{3,})(.*)$', stripped)
            if m:
                marker, rest = m.group(1), m.group(2)
                if not fence_char:
                    if marker[0] == '~' or '`' not in rest:
                        fence_char, fence_len = marker[0], len(marker)
                        continue
                elif marker[0] == fence_char and len(marker) >= fence_len and not rest.strip():
                    fence_char, fence_len = '', 0
                    continue
        if not fence_char and line == '<!-- CRITICAL_NONBLOCK -->':
            return True
    return False


def report_finding_counts(text):
    """Return ({perspective: (crit, warn)}, table_verified) from the last typed-verdict table."""
    lines = text.splitlines()
    heading_idx = -1
    for idx, line in enumerate(lines):
        if line == TYPED_SUMMARY_HEADING:
            heading_idx = idx
    if heading_idx < 0:
        return {}, False
    table_idx = -1
    for idx in range(heading_idx + 1, len(lines)):
        if lines[idx] == TYPED_SUMMARY_HEADER:
            table_idx = idx
            break
        if lines[idx].startswith('#'):
            break
    if (table_idx < 0 or table_idx + 1 >= len(lines)
            or not lines[table_idx + 1].startswith('| --- |')):
        return {}, False
    per_persp = {}
    for line in lines[table_idx + 2:]:
        if not line.startswith('|'):
            break
        cells = [cell.strip() for cell in line.strip('|').split('|')]
        if len(cells) != 7:
            return {}, False
        persp = cells[0].rsplit('/', 1)[-1].strip()
        if not persp:
            return {}, False
        try:
            crit = int(cells[1])
            warn = int(cells[2])
        except ValueError:
            return {}, False
        if crit < 0 or warn < 0:
            return {}, False
        prev_c, prev_w = per_persp.get(persp, (0, 0))
        per_persp[persp] = (prev_c + crit, prev_w + warn)
    if not per_persp:
        return {}, False
    return per_persp, True


def sha256_arg(value, name):
    if value and (len(value) != 64 or any(c not in '0123456789abcdef' for c in value)):
        raise ValueError('invalid ' + name)
    return value


def tasks_csv(value):
    values = value.split(',') if value else []
    if any(not x or any(c not in 'abcdefghijklmnopqrstuvwxyz0123456789-' for c in x)
           for x in values):
        raise ValueError('invalid required perspectives')
    return set(values)


def is_ancestor_commit(old, new):
    """False when either object is missing. A commit is an ancestor of itself."""
    if not old or not new:
        return False
    result = subprocess.run(['git', 'merge-base', '--is-ancestor', old, new],
                            capture_output=True)
    return result.returncode == 0


def diff_at(base_oid, head_oid):
    data = subprocess.check_output(
        ['git', 'diff', '--binary', base_oid + '...' + head_oid])
    return hashlib.sha256(data).hexdigest()


def base_advance_ok(older, newer_base):
    """Accept a base move only when the recorded diff at the recorded HEAD is unchanged.

    The comparison head is the recorded one. A later fix commit must not look like a
    diff change, and a move that is not an ancestor (rebase, missing object) is rejected.
    """
    if older['base'] == newer_base:
        return True
    if not is_ancestor_commit(older['base'], newer_base):
        return False
    try:
        actual = diff_at(newer_base, older['head'])
    except subprocess.CalledProcessError:
        return False
    return actual == older['diff']


def inspect(record, seen=None):
    """Validate archived lineage; never infer successful tasks from Markdown prose."""
    seen = set() if seen is None else set(seen)
    if not isinstance(record, dict) or record.get('schema') != 1:
        raise ValueError('missing/unknown review evidence schema')
    rid = record['id']
    if rid in seen:
        raise ValueError('cyclic review evidence')
    seen.add(rid)
    if digest(record['report']) != record['report_sha256']:
        raise ValueError('review report changed')
    text = Path(record['report']).read_text(encoding='utf-8')
    # Escaped to keep the source ASCII.
    if text.splitlines()[0] != '# Multi-CLI Review \u2014 Integrated Report':
        raise ValueError('not an integrated review report')
    if '<!-- CRITICAL_BLOCK -->' in text.splitlines():
        raise ValueError('blocking Critical in review evidence')
    plan, results = record['plan'], record['results']
    if not plan or len(set(plan)) != len(plan) or set(plan) != set(results):
        raise ValueError('review evidence has missing/duplicate planned tasks')
    complete = set()
    for task, state in results.items():
        if state == 'complete':
            complete.add(task.split(':', 1)[1])
        elif state != 'unavailable':
            raise ValueError('incomplete review task: ' + task)
    if 'unavailable' in results.values():
        main = record['main']
        main_tasks = [task for task in plan if task.split(':', 1)[0] == main]
        if not main or not main_tasks or any(results[task] != 'complete' for task in main_tasks):
            raise ValueError('unavailable sub-CLI has no completed main review')
        if any(state == 'unavailable' and task.split(':', 1)[0] == main
               for task, state in results.items()):
            raise ValueError('main reviewer cannot be waived')
    if not complete:
        raise ValueError('no completed review tasks')
    complete |= {task.split(':', 1)[1] for task, state in results.items() if state == 'unavailable'}
    prior = record.get('prior')
    if prior:
        inspect(prior, seen)
        if prior['finished_ns'] > record['started_ns']:
            raise ValueError('prior review order/subject mismatch')
        for key in ('root', 'branch', 'base_ref', 'head', 'remotes', 'diff'):
            if prior['subject'][key] != record['subject'][key]:
                raise ValueError('prior review order/subject mismatch')
        if not base_advance_ok(prior['subject'], record['subject']['base']):
            raise ValueError('prior review order/subject mismatch')
    parent = record.get('parent')
    if parent:
        previous = inspect(parent, seen)
        for key in ('root', 'branch', 'base_ref', 'remotes'):
            if parent['subject'][key] != record['subject'][key]:
                raise ValueError('partial review lineage changed ' + key)
        if not base_advance_ok(parent['subject'], record['subject']['base']):
            raise ValueError('partial review lineage changed base')
        ancestor(parent['subject']['head'], record['subject']['head'])
        if parent['finished_ns'] > record['started_ns'] or not complete <= previous:
            raise ValueError('partial review has no matching full-review coverage')
        # Boundary reviews require a fresh prior review at every new HEAD.
        if parent.get('prior') and not prior:
            raise ValueError('partial review lost required prior review')
        complete |= previous
    return complete


def verify(record, args, historical=False):
    coverage = inspect(record)
    try:
        current = subject(record['subject']['base_ref'], args.output)
    except subprocess.CalledProcessError:
        # An unrelated root has no merge base, so the three-dot diff cannot be read.
        # That is a rejected base move, not an uncaught git failure.
        if historical:
            raise ValueError('previous review subject changed base')
        raise ValueError('review evidence does not match current HEAD/base/repository')
    accepted_advance = False
    if historical:
        for key in ('root', 'branch', 'base_ref', 'remotes'):
            if current[key] != record['subject'][key]:
                raise ValueError('previous review subject changed ' + key)
        if not base_advance_ok(record['subject'], current['base']):
            raise ValueError('previous review subject changed base')
        if current['base'] != record['subject']['base']:
            accepted_advance = True
        ancestor(record['subject']['head'], current['head'])
    else:
        for key in ('root', 'branch', 'base_ref', 'head', 'remotes', 'diff'):
            if current[key] != record['subject'][key]:
                raise ValueError('review evidence does not match current HEAD/base/repository')
        if not base_advance_ok(record['subject'], current['base']):
            raise ValueError('review evidence does not match current HEAD/base/repository')
        if current['base'] != record['subject']['base']:
            accepted_advance = True
    if args.base:
        resolved = git('rev-parse', '--verify', args.base + '^{commit}')
        if resolved != record['subject']['base']:
            if not base_advance_ok(record['subject'], resolved):
                raise ValueError('review evidence base mismatch')
            accepted_advance = True
    if accepted_advance:
        # Diagnostic only. stdout stays the perspective CSV, and the receipt is not rewritten.
        print('base advanced, diff unchanged', file=sys.stderr)
    if not tasks_csv(args.required) <= coverage:
        raise ValueError('missing required review perspectives')
    if args.prior_required:
        if not record.get('prior') or not tasks_csv(args.prior_required) <= inspect(record['prior']):
            raise ValueError('missing required prior review perspectives')
    return coverage


def is_safe_token(value):
    return (bool(value) and value not in ('.', '..')
            and all(c in 'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-'
                    for c in value))


def extract_owners(record, seen=None):
    """Return ordered {perspective: [cli, ...]} from a review evidence lineage."""
    seen = set() if seen is None else set(seen)
    if not isinstance(record, dict) or record.get('schema') != 1:
        raise ValueError('missing/unknown review evidence schema')
    rid = record['id']
    if not isinstance(rid, str) or not rid:
        raise ValueError('invalid review evidence id')
    if rid in seen:
        raise ValueError('cyclic review evidence')
    seen.add(rid)
    plan = record['plan']
    if (not isinstance(plan, list) or not plan
            or any(not isinstance(task, str) for task in plan)
            or len(set(plan)) != len(plan)):
        raise ValueError('review evidence has missing/duplicate planned tasks')
    parent = record.get('parent')
    if parent is not None:
        if not isinstance(parent, dict):
            raise ValueError('invalid parent review evidence')
        owners = extract_owners(parent, seen)
    else:
        owners = {}
    current = {}
    for task in plan:
        parts = task.split(':')
        if len(parts) != 2 or not all(is_safe_token(part) for part in parts):
            raise ValueError('invalid planned task in review evidence: ' + task)
        cli, perspective = parts
        current.setdefault(perspective, []).append(cli)
    owners.update(current)
    return owners


def effective_findings(record, seen=None):
    """Walk parent lineage oldest->newest; each run updates only the perspectives it ran."""
    seen = set() if seen is None else set(seen)
    rid = record['id']
    if rid in seen:
        raise ValueError('cyclic review evidence')
    seen.add(rid)
    counts = effective_findings(record['parent'], seen) if record.get('parent') else {}
    report_text = Path(record['report']).read_text(encoding='utf-8')
    if has_trailing_nonblock_marker(report_text):
        raise ValueError('non-blocking Critical in review evidence')
    per_persp, table_ok = report_finding_counts(report_text)
    if not table_ok:
        raise ValueError('review evidence lacks verifiable typed verdict summary')
    for persp, (crit, warn) in per_persp.items():
        if crit > 0:
            raise ValueError('parent review has unresolved Critical findings')
        counts[persp] = (crit, warn)
    if record.get('prior'):
        counts = {k: v for k, v in counts.items() if not k.startswith('prior:')}
        prior_counts = effective_findings(record['prior'], seen)
        for persp, (crit, warn) in prior_counts.items():
            if crit > 0:
                raise ValueError('prior review has unresolved Critical findings')
            counts['prior:' + persp] = (crit, warn)
    return counts


def check_continue(record, base='', perspectives=''):
    """Verify parent evidence for converged continuation; return 'converged' or 'verify-warning'."""
    coverage = inspect(record)
    eff = effective_findings(record)
    if perspectives:
        normalized = ','.join(p for p in re.split(r'[,\s]+', perspectives.strip()) if p)
        if not normalized:
            raise ValueError('invalid required perspectives')
        requested = tasks_csv(normalized)
        if not requested <= coverage:
            raise ValueError('requested perspective not covered by parent review evidence')
    try:
        current = subject(record['subject']['base_ref'], require_clean=False, include_diff=False)
    except subprocess.CalledProcessError:
        raise ValueError('previous review subject changed base')
    for key in ('root', 'branch', 'base_ref', 'remotes'):
        if current[key] != record['subject'][key]:
            raise ValueError('previous review subject changed ' + key)
    if not base_advance_ok(record['subject'], current['base']):
        raise ValueError('previous review subject changed base')
    ancestor(record['subject']['head'], current['head'])
    if base:
        resolved_ref = resolve_base_ref(base)
        resolved = git('rev-parse', '--verify', resolved_ref + '^{commit}')
        if resolved != record['subject']['base'] and not base_advance_ok(record['subject'], resolved):
            raise ValueError('review evidence base mismatch')
    total_warn = sum(warn for _, warn in eff.values())
    return 'converged' if total_warn == 0 else 'verify-warning'


_LAUNCH_VALUE_OPTS = frozenset({
    '--task', '--continue-review', '--base', '--perspective',
    '--description', '--output-dir', '--config', '--cli', '--exclude-cli',
    '--exclude-perspective', '--require-prior-review', '--mode', '--strategy',
    '--timeout', '--github-input', '--invocation-display', '--wrapper-route',
    '--route', '--set-reviewers', '--extract-subagent-response', '--target-worktree',
})
_NON_LAUNCH_FLAGS = frozenset({
    '--archive-only', '--dry-run', '--print-reviewers', '--set-reviewers',
    '--help', '-h', '--staged', '--list-perspectives', '--print-toolkit-root',
})


def _collapse_line_continuations(cmd):
    """Remove unquoted/double-quoted backslash-newline continuations, preserving single quotes."""
    out = []
    in_sq = False
    in_dq = False
    i = 0
    n = len(cmd)
    while i < n:
        ch = cmd[i]
        if in_sq:
            out.append(ch)
            if ch == "'":
                in_sq = False
            i += 1
        elif ch == '\\' and i + 1 < n:
            if cmd[i + 1] == '\n':
                i += 2
                continue
            if cmd[i + 1] == '\r' and i + 2 < n and cmd[i + 2] == '\n':
                i += 3
                continue
            out.append(ch)
            out.append(cmd[i + 1])
            i += 2
        elif ch == "'" and not in_dq:
            in_sq = True
            out.append(ch)
            i += 1
        elif ch == '"':
            in_dq = not in_dq
            out.append(ch)
            i += 1
        else:
            out.append(ch)
            i += 1
    return ''.join(out)


def _split_shell_segments(cmd):
    """Split a shell command into segments while preserving quoted strings and redirections."""
    collapsed = _collapse_line_continuations(cmd)
    lexer = shlex.shlex(collapsed, posix=True, punctuation_chars=';&|\n')
    lexer.whitespace = ' \t\r'
    lexer.whitespace_split = True
    tokens = list(lexer)
    segments = []
    cur = []
    i = 0
    while i < len(tokens):
        tok = tokens[i]
        # Preserve fd redirections like `2>&1`, `>&2`, `&>file` without splitting segment.
        if tok.endswith('>') and i + 1 < len(tokens) and tokens[i + 1].startswith('&'):
            cur.append(tok)
            cur.append(tokens[i + 1])
            i += 2
            continue
        if tok == '&' and i + 1 < len(tokens) and tokens[i + 1].startswith('>'):
            cur.append(tok)
            cur.append(tokens[i + 1])
            i += 2
            continue
        if tok in ('>&', '&>', '&>>'):
            cur.append(tok)
            i += 1
            continue
        if tok in ('&&', '||', ';', '|', '&') or '\n' in tok and set(tok) <= {'\n', ';', '&', '|'}:
            if cur:
                segments.append(cur)
                cur = []
            i += 1
            continue
        cur.append(tok)
        i += 1
    if cur:
        segments.append(cur)
    return segments


def _extract_launch_argv(toks):
    """Strip env/control/wrapper/shell prefixes; return review-script argv or None."""
    n = len(toks)
    i = 0
    while i < n:
        t = toks[i]
        if re.match(r'^[A-Za-z_][A-Za-z0-9_]*=', t):
            i += 1
        elif t in ('!', 'if', 'elif', 'then', 'else', 'do', 'while', 'until', '{', '('):
            i += 1
        elif t in ('command', 'nohup', 'time', 'exec', 'builtin'):
            i += 1
        elif t == 'env':
            i += 1
            while i < n and toks[i].startswith('-'):
                i += 2 if toks[i] in ('-u', '-C', '-S') else 1
        elif t == 'nice':
            i += 1
            while i < n and toks[i].startswith('-'):
                i += 2 if toks[i] == '-n' else 1
        elif t in ('timeout', 'gtimeout'):
            i += 1
            while i < n and toks[i].startswith('-'):
                i += 2 if toks[i] in ('-k', '-s', '--kill-after', '--signal') else 1
            if i < n:
                i += 1
        else:
            break
    if i >= n:
        return None
    base_cmd = os.path.basename(toks[i])
    if base_cmd in ('bash', 'sh', 'zsh'):
        i += 1
        while i < n and toks[i].startswith('-'):
            i += 1
    if i >= n:
        return None
    script = os.path.basename(toks[i])
    if script not in ('multi-review.sh', 'codex-review.sh', 'multi-agent.sh'):
        return None
    return toks[i + 1:]


def _parse_review_launch(argv):
    """Return None if not a review launch, else dict(continue_path, base, persps, error)."""
    task = ''
    cont = ''
    base = ''
    persps = []
    fresh_or_resume = False
    override_plan = False
    i = 0
    n = len(argv)
    while i < n:
        a = argv[i]
        if a in _NON_LAUNCH_FLAGS or a.startswith(('--archive-only=', '--set-reviewers=', '--print-toolkit-root=')):
            return None
        if a in ('--fresh', '--resume'):
            fresh_or_resume = True
            i += 1
            continue
        if a.startswith('--task='):
            task = a.split('=', 1)[1]
            i += 1
            continue
        if a.startswith('--mode='):
            val = a.split('=', 1)[1]
            if val in ('pair', 'cross-model'):
                override_plan = True
            i += 1
            continue
        if a.startswith('--route='):
            val = a.split('=', 1)[1]
            if val in ('fast', 'full'):
                override_plan = True
            i += 1
            continue
        if a.startswith('--cli='):
            override_plan = True
            i += 1
            continue
        if a in _LAUNCH_VALUE_OPTS:
            val = argv[i + 1] if i + 1 < n else ''
            if a == '--task':
                task = val
            elif a == '--continue-review':
                cont = val if val and not val.startswith('-') else ''
            elif a == '--base':
                base = val if val and not val.startswith('-') else ''
            elif a == '--perspective':
                if val and not val.startswith('-'):
                    persps.append(val)
            elif a == '--cli':
                override_plan = True
            elif a == '--mode' and val in ('pair', 'cross-model'):
                override_plan = True
            elif a == '--route' and val in ('fast', 'full'):
                override_plan = True
            i += 2
            continue
        i += 1
    if task not in ('', 'review'):
        return None
    error = ''
    if not cont:
        error = 'missing --continue-review in review launch segment'
    elif fresh_or_resume:
        error = '--continue-review cannot be combined with --fresh or --resume'
    elif override_plan and not persps:
        error = '--continue-review with --cli/--mode/--route requires explicit --perspective'
    return dict(continue_path=cont, base=base, persps=','.join(persps), error=error)


def check_continue_cmd(cmd, cwd):
    """Validate all review launch segments in a shell command string."""
    segments = _split_shell_segments(cmd)
    launches = []
    for seg in segments:
        argv = _extract_launch_argv(seg)
        if argv is None:
            continue
        parsed = _parse_review_launch(argv)
        if parsed is not None:
            launches.append(parsed)
    if not launches:
        raise ValueError('no review launch segment found')
    verdict = 'converged'
    base_cwd = Path(cwd) if cwd else Path.cwd()
    for item in launches:
        if item['error']:
            raise ValueError(item['error'])
        target = Path(item['continue_path'])
        if not target.is_absolute():
            target = base_cwd / target
        seg_verdict = check_continue(load(target), base=item['base'], perspectives=item['persps'])
        if seg_verdict == 'verify-warning':
            verdict = 'verify-warning'
    return verdict


def main():
    # The producer runs this file from bytes pinned at start, fed on stdin (`python3 -I -`),
    # where argv[0] is '-'; keep usage messages naming the file in both forms.
    parser = argparse.ArgumentParser(prog='review-evidence.py', description=__doc__)
    parser.add_argument('action', choices=['begin', 'finish', 'verify', 'owners', 'check-continue', 'check-continue-cmd'])
    parser.add_argument('--file', default='')
    parser.add_argument('--output', default='')
    parser.add_argument('--base', default='')
    parser.add_argument('--plan', default='')
    parser.add_argument('--main', default='')
    parser.add_argument('--results', default='')
    parser.add_argument('--prior', default='')
    parser.add_argument('--parent', default='')
    parser.add_argument('--parent-sha256', default='')
    parser.add_argument('--print-sha256', action='store_true')
    parser.add_argument('--required', default='')
    parser.add_argument('--prior-required', default='')
    parser.add_argument('--perspectives', default='')
    parser.add_argument('--cwd', default='')
    parser.add_argument('--cmd', default='')
    # begin / finish only (verify ignores both). Digest of the producer bytes the
    # orchestrator pinned at start: once begin records one, finish must present the same
    # one. Provenance, not part of the verified subject.
    parser.add_argument('--producer-sha256', default='')
    # Digest of integrated-report.md taken right after the orchestrator generated it.
    parser.add_argument('--report-sha256', default='')
    args = parser.parse_args()
    if args.action != 'check-continue-cmd' and not args.file:
        parser.error('the following arguments are required: --file')
    if args.action not in ('owners', 'check-continue', 'check-continue-cmd') and not args.output:
        parser.error('the following arguments are required: --output')
    if args.action not in ('verify', 'check-continue', 'check-continue-cmd'):
        sha256_arg(args.producer_sha256, 'producer digest')
        sha256_arg(args.report_sha256, 'report digest')
        sha256_arg(args.parent_sha256, 'parent digest')
    if args.action == 'owners':
        record, file_digest = load_with_digest(args.file)
        owners = extract_owners(record)
        if args.print_sha256:
            print('sha256:' + file_digest)
        for perspective, clis in owners.items():
            for cli in clis:
                print(cli + ':' + perspective)
        return
    if args.action == 'check-continue':
        target = Path(args.file)
        if not target.is_absolute() and args.cwd:
            target = Path(args.cwd) / target
        verdict = check_continue(load(target), base=args.base, perspectives=args.perspectives)
        print(verdict)
        return
    if args.action == 'check-continue-cmd':
        verdict = check_continue_cmd(args.cmd, args.cwd)
        print(verdict)
        return
    if args.action == 'begin':
        prior = load(args.prior) if args.prior else None
        if args.parent:
            parent, parent_digest = load_with_digest(args.parent)
            if args.parent_sha256 and parent_digest != args.parent_sha256:
                raise ValueError('continued review evidence changed between plan and begin')
        else:
            if args.parent_sha256:
                raise ValueError('parent digest requires --parent')
            parent = None
        if prior:
            verify(prior, args)
        if parent:
            verify(parent, args, historical=True)
        plan = args.plan.split()
        if not plan or len(set(plan)) != len(plan) or any(
                len(task.split(':')) != 2 or not all(task.split(':')) for task in plan):
            raise ValueError('missing review plan')
        # begin has just read prior/parent as finished records, so this review starts after
        # them by causality. The wall clock can step back between two runs (observed under
        # load in WSL), so a finish up to 1 s ahead raises the start. A larger gap is
        # not a step: the start stays at the clock and verify refuses the order as before.
        now = time.time_ns()
        started_ns = max([now] + [r['finished_ns'] for r in (prior, parent)
                                  if r and r['finished_ns'] - now <= CLOCK_STEP_NS])
        record = dict(schema=1, id=uuid.uuid4().hex,
                      subject=subject(args.base, args.output), plan=plan, main=args.main,
                      prior=prior, parent=parent, started_ns=started_ns)
        if args.producer_sha256:
            record['producer_sha256'] = args.producer_sha256
        write(args.file, record)
    elif args.action == 'finish':
        record = load(args.file)
        if not isinstance(record, dict):
            raise ValueError('invalid review evidence start record')
        if record.get('producer_sha256', '') != args.producer_sha256:
            raise ValueError('review evidence producer changed between begin and finish')
        try:
            current = subject(record['subject']['base_ref'], args.output)
        except subprocess.CalledProcessError:
            raise ValueError('repository changed during review')
        for key in ('root', 'branch', 'base_ref', 'head', 'remotes', 'diff'):
            if current[key] != record['subject'][key]:
                raise ValueError('repository changed during review')
        if not base_advance_ok(record['subject'], current['base']):
            raise ValueError('repository changed during review')
        if current['base'] != record['subject']['base']:
            # Keep the start-time base in the receipt; verify applies the same ancestor + fixed-diff rule.
            print('base advanced, diff unchanged', file=sys.stderr)
        rows = [row.split('\t') for row in Path(args.results).read_text(encoding='utf-8').splitlines()]
        if any(len(row) != 2 for row in rows) or len({row[0] for row in rows}) != len(rows):
            raise ValueError('invalid/duplicate task result')
        # The task set must be the begin plan; the states stay verify's to judge (an
        # unsuccessful run is still recorded, and verify refuses it).
        if {row[0] for row in rows} != set(record['plan']):
            raise ValueError('task results do not match the review plan')
        report = Path(args.output) / 'integrated-report.md'
        # Read once: the bytes compared with the generation-time digest are the bytes archived.
        content = report.read_bytes()
        if args.report_sha256 and hashlib.sha256(content).hexdigest() != args.report_sha256:
            raise ValueError('integrated report changed after it was generated')
        archive = Path(args.output) / '.evidence' / record['id'] / 'report.md'
        archive.parent.mkdir(parents=True, exist_ok=True)
        archive.write_bytes(content)
        archive.chmod(0o600)
        record.update(results=dict(rows), report=str(archive.resolve()),
                      source_report=str(report.resolve()), report_sha256=digest(archive),
                      finished_ns=time.time_ns())
        # Record unsuccessful runs too; verify refuses them. Never reuse previous success.
        write(Path(args.output) / 'review-evidence.json', record)
    else:
        record = load(args.file)
        coverage = verify(record, args)
        if Path(record['source_report']).resolve() != (Path(args.output) / 'integrated-report.md').resolve():
            raise ValueError('review evidence report path mismatch')
        if digest(record['source_report']) != record['report_sha256']:
            raise ValueError('current integrated report changed')
        print(','.join(sorted(coverage)))


if __name__ == '__main__':
    try:
        main()
    except (ValueError, KeyError, IndexError, TypeError, OSError,
            subprocess.CalledProcessError) as error:
        print('ERROR: review evidence: ' + str(error), file=sys.stderr)
        sys.exit(1)
