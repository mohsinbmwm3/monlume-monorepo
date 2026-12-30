#!/usr/bin/env python3
"""Static check that the Swift wire DTOs (ios/MonLume/Core/Networking/DTO/ResponseDTOs.swift) match the backend's real
example responses (contracts/api-examples), and optionally a live local backend.

For every JSON object: each non-optional Swift property must be present; every JSON key must be a Swift property (extra keys
are reported, because the app would silently ignore them). Every key ending in "Minor" must be a string matching the money
pattern or null. Usage:
    python3 scripts/check-wire-contract.py                       # examples only
    python3 scripts/check-wire-contract.py --live http://127.0.0.1:8787
"""
import json, re, sys, os, urllib.request, urllib.error

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SWIFT = os.path.join(ROOT, 'ios/MonLume/Core/Networking/DTO/ResponseDTOs.swift')
MONEY = re.compile(r'^-?(0|[1-9][0-9]{0,13}|100000000000000)$')

def parse_structs(src):
    """Returns {qualified name: {prop: (type, optional)}} for nested structs."""
    structs, stack, depth = {}, [], 0
    for raw in src.split('\n'):
        line = raw.split('//')[0]
        m = re.match(r'\s*struct (\w+)', line)
        if m:
            stack.append((m.group(1), depth)); structs['.'.join(n for n, _ in stack)] = {}
        p = re.match(r'\s*var (\w+): (.+?)\s*(\{.*)?$', line)
        if p and stack and not line.strip().startswith('var isLoading') and '{ get }' not in line:
            t = p.group(2).strip()
            structs['.'.join(n for n, _ in stack)][p.group(1)] = (t.rstrip('?'), t.endswith('?'))
        depth += line.count('{') - line.count('}')
        while stack and depth <= stack[-1][1]:
            stack.pop()
    return structs

def resolve(structs, scope, tname):
    parts = scope.split('.')
    while parts:
        cand = '.'.join(parts + [tname])
        if cand in structs: return cand
        parts.pop()
    return tname if tname in structs else None

problems, notes = [], []

def check(structs, scope, value, path):
    props = structs[scope]
    if not isinstance(value, dict):
        problems.append(f'{path}: expected object for {scope}'); return
    for k, (t, opt) in props.items():
        if k not in value and not opt: problems.append(f'{path}.{k}: required by {scope} but absent')
    for k, v in value.items():
        if k not in props:
            notes.append(f'{path}.{k}: in JSON but not in {scope} (ignored by the app)'); continue
        t, opt = props[k]
        if k.endswith('Minor') or t == 'MinorString':
            if v is None:
                if not opt: problems.append(f'{path}.{k}: null for non-optional money')
            elif not (isinstance(v, str) and MONEY.match(v)): problems.append(f'{path}.{k}: not a money string: {v!r}')
            continue
        if v is None:
            if not opt: problems.append(f'{path}.{k}: null for non-optional {t}')
            continue
        arr = re.match(r'\[(.+)\]$', t)
        if arr and ':' not in arr.group(1):
            inner = arr.group(1)
            sub = resolve(structs, scope, inner)
            if not isinstance(v, list): problems.append(f'{path}.{k}: expected array'); continue
            if sub:
                for i, e in enumerate(v): check(structs, sub, e, f'{path}.{k}[{i}]')
            continue
        sub = resolve(structs, scope, t)
        if sub: check(structs, sub, v, f'{path}.{k}')

def invariants(name, d):
    out = []
    if name == 'overview':
        nw = d['netWorth']
        if int(nw['assetsMinor']) - int(nw['liabilitiesMinor']) != int(nw['netWorthMinor']): out.append('netWorth arithmetic')
        for c in d['cards']['items']:
            if c['exposureMinor'] is None and c['complete']: out.append(f"{c['cardId']}: unknown exposure marked complete")
    if name == 'charges-audit':
        g = int(d['interestMinor']) + int(d['feesMinor']) + int(d['taxesMinor'])
        if g != int(d['grossChargesMinor']): out.append('gross charges')
        if g - int(d['verifiedReversalsMinor']) != int(d['netChargesMinor']): out.append('net charges')
    if name == 'cost-of-credit':
        c = d['charges']
        if int(c['interestMinor']) + int(c['feesMinor']) + int(c['taxesMinor']) - int(c['reversalsMinor']) != int(c['netMinor']): out.append('charges net')
        cats = set('purchase payment refund financeInterest lateFee emiProcessingFee annualFee forexMarkup otherFee gst reversal emiConversion emiInstalment adjustment'.split())
        for x in d['byCategory']:
            if x['category'] not in cats: out.append(f"unknown category {x['category']}")
    return out

def main():
    structs = parse_structs(open(SWIFT).read())
    targets = {'me': 'MeDTO', 'overview': 'OverviewDTO', 'charges-audit': 'ChargesAuditDTO', 'cost-of-credit': 'CostOfCreditDTO'}
    sources = []
    for n in targets:
        sources.append((f'example:{n}', n, json.load(open(os.path.join(ROOT, f'contracts/api-examples/{n}.response.json')))))
    if '--live' in sys.argv:
        base = sys.argv[sys.argv.index('--live') + 1].rstrip('/')
        def get(path, ident):
            req = urllib.request.Request(base + path, headers={'x-local-identity': ident})
            try:
                with urllib.request.urlopen(req, timeout=5) as r: return json.load(r)
            except urllib.error.HTTPError as e: return {'__status': e.code}
        sources += [('live:alice:me', 'me', get('/v1/me', 'alice')), ('live:bob:me', 'me', get('/v1/me', 'bob')),
                    ('live:alice:overview', 'overview', get('/v1/overview', 'alice')),
                    ('live:alice:charges-audit', 'charges-audit', get('/v1/audit/charges?from=2026-12-01&to=2026-12-31', 'alice')),
                    ('live:alice:cost-of-credit', 'cost-of-credit', get('/v1/cost-of-credit', 'alice'))]
    for label, n, data in sources:
        check(structs, targets[n], data, label)
        for p in invariants(n, data): problems.append(f'{label}: invariant failed: {p}')
    for n in notes: print('note:', n)
    for p in problems: print('PROBLEM:', p)
    print(f'{len(sources)} responses checked against {len(structs)} Swift structs: {len(problems)} problem(s), {len(notes)} note(s)')
    sys.exit(1 if problems else 0)

main()
