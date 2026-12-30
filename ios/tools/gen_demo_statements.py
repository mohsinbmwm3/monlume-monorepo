#!/usr/bin/env python3
"""Generates the fictional demo statements (Swift), golden JSON fixtures and expected results from one definition.
Includes an independent reference implementation of the rules in contracts/API_CONTRACT.md, used to cross-check the Swift engine.
Run from the repo root:  python3 tools/gen_demo_statements.py"""
import json, os, datetime as dt
from collections import defaultdict
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))          # ios/
REPO = os.path.dirname(ROOT)                                                  # monorepo root

CHARGE_GROUP = {'financeInterest': 'interest', 'lateFee': 'fees', 'emiProcessingFee': 'fees', 'annualFee': 'fees',
                'forexMarkup': 'fees', 'otherFee': 'fees', 'gst': 'taxes', 'reversal': 'reversals'}
# card: (statement day, name, Dec printed closing = remaining billed in the seed)
CARDS = {'aurora': (18, 'Aurora Card', 110000), 'atlas': (20, 'Atlas Card', 42000),
         'horizon': (22, 'Horizon Card', 38000), 'orbit': (25, 'Orbit Card', 44900)}
D, C = 'debit', 'credit'
# (id or None, (month, day), title, rupees, category, direction, linkedLineID, provenance)
L = {
 ('aurora', 10): [(None,(10,3),'Travel booking',40000,'purchase',D,None,'demo'),
                  (None,(10,9),'Bill payment from bank',35000,'payment',C,None,'demo'),
                  (None,(10,12),'International merchant',32000,'purchase',D,None,'demo'),
                  (None,(10,12),'Forex markup',640,'forexMarkup',D,None,'demo'),
                  (None,(10,12),'GST on charges',115,'gst',D,None,'demo'),
                  (None,(10,15),'Annual membership fee',2500,'annualFee',D,None,'demo'),
                  (None,(10,15),'GST on charges',450,'gst',D,None,'demo'),
                  (None,(10,18),'Finance charge',4100,'financeInterest',D,None,'demo')],
 ('aurora', 11): [(None,(10,24),'Online shopping',18000,'purchase',D,None,'demo'),
                  (None,(11,5),'Travel booking',52000,'purchase',D,None,'demo'),
                  (None,(11,10),'Bill payment from bank',60000,'payment',C,None,'demo'),
                  (None,(11,18),'Finance charge',4900,'financeInterest',D,None,'demo'),
                  (None,(11,18),'GST on charges',880,'gst',D,None,'demo')],
 ('aurora', 12): [('tx-f2',(11,28),'EMI processing fee',3000,'emiProcessingFee',D,None,'demo'),
                  (None,(12,5),'Fuel and dining',24000,'purchase',D,None,'demo'),
                  (None,(12,7),'Online shopping',14000,'purchase',D,None,'demo'),
                  ('tx-p1',(12,12),'Electronics store',45000,'purchase',D,None,'demo'),
                  (None,(12,12),'EMI conversion, Electronics store',45000,'emiConversion',C,'tx-p1','demo'),
                  ('tx-p4',(12,14),'Bill payment from bank',30000,'payment',C,None,'demo'),
                  ('tx-i2',(12,18),'Finance charge',5440,'financeInterest',D,None,'demo'),
                  ('tx-t2',(12,18),'GST on charges',2200,'gst',D,None,'demo')],
 ('atlas', 10): [(None,(10,2),'Grocery delivery',21000,'purchase',D,None,'demo'),
                 (None,(10,11),'Bill payment from bank',20000,'payment',C,None,'demo'),
                 (None,(10,20),'Finance charge',1900,'financeInterest',D,None,'demo')],
 ('atlas', 12): [(None,(11,26),'Utilities and subscriptions',16000,'purchase',D,None,'demo'),
                 (None,(12,8),'Bill payment from bank',25000,'payment',C,None,'demo'),
                 ('tx-p2',(12,9),'Grocery delivery',9000,'purchase',D,None,'demo'),
                 ('tx-i4',(12,20),'Finance charge',2300,'financeInterest',D,None,'demo')],
 ('horizon', 10): [(None,(10,4),'Marketplace purchase',14000,'purchase',D,None,'demo'),
                   (None,(10,6),'Vehicle EMI instalment, principal',21000,'emiInstalment',D,None,'demo'),
                   (None,(10,14),'Bill payment from bank',45000,'payment',C,None,'demo'),
                   (None,(10,22),'Finance charge, revolving and EMI',6500,'financeInterest',D,None,'demo'),
                   (None,(10,22),'GST on charges',1170,'gst',D,None,'demo')],
 ('horizon', 11): [(None,(11,6),'Vehicle EMI instalment, principal',21000,'emiInstalment',D,None,'demo'),
                   (None,(11,9),'Marketplace purchase',11000,'purchase',D,None,'demo'),
                   (None,(11,15),'Bill payment from bank',40000,'payment',C,None,'demo'),
                   (None,(11,22),'Finance charge, revolving and EMI',6350,'financeInterest',D,None,'demo'),
                   (None,(11,22),'GST on charges',1143,'gst',D,None,'demo')],
 ('horizon', 12): [('tx-f1',(12,3),'EMI processing fee',3800,'emiProcessingFee',D,None,'demo'),
                   (None,(12,3),'Vehicle EMI instalment, principal',21000,'emiInstalment',D,None,'demo'),
                   (None,(12,7),'Marketplace purchase',14000,'purchase',D,None,'demo'),
                   ('tx-r1',(12,15),'Fee reversal, linked to EMI processing fee',1140,'reversal',C,'tx-f1','demo'),
                   ('tx-p5',(12,19),'Marketplace refund',4200,'refund',C,None,'demo'),
                   ('tx-i1',(12,22),'Finance charge, revolving and EMI',6200,'financeInterest',D,None,'demo'),
                   ('tx-t1',(12,22),'GST on charges',2760,'gst',D,None,'demo')],
 ('orbit', 10): [(None,(10,2),'Electronics and bills',27000,'purchase',D,None,'demo'),
                 (None,(10,13),'Bill payment from bank',30000,'payment',C,None,'demo'),
                 (None,(10,19),'Hotel, low-confidence OCR',8500,'purchase',D,None,'estimated'),
                 (None,(10,25),'Finance charge',3600,'financeInterest',D,None,'demo')],
 ('orbit', 11): [(None,(10,28),'Online shopping',9000,'purchase',D,None,'demo'),
                 (None,(11,12),'Bill payment from bank',35000,'payment',C,None,'demo'),
                 (None,(11,14),'Late payment fee',1000,'lateFee',D,None,'demo'),
                 (None,(11,14),'GST on charges',180,'gst',D,None,'demo'),
                 (None,(11,25),'Finance charge',3800,'financeInterest',D,None,'demo')],
 ('orbit', 12): [(None,(11,27),'Electronics and bills',27000,'purchase',D,None,'demo'),
                 ('tx-p3',(12,11),'Airline',10100,'purchase',D,None,'demo'),
                 (None,(12,15),'Bill payment from bank',40000,'payment',C,None,'demo'),
                 ('tx-i3',(12,25),'Finance charge',3900,'financeInterest',D,None,'demo')],
}
# Deliberate, fictional demo conditions:
#  - Orbit Nov: printed closing is 1,500 above the listed lines (unexplained difference).
#  - Atlas has no Nov statement; its Oct closing is 7,300 below the Dec opening (activity in the missing month).
DELTA = {('orbit', 11): 1500}
ATLAS_GAP = 7300


def d(y, m, day): return dt.date(y, m, day)


def build():
    stmts = []
    for card, (day, name, close12) in CARDS.items():
        months = sorted(m for (c, m) in L if c == card)
        closing = {12: close12}
        res = {}
        for m in sorted(months, reverse=True):
            lines = L[(card, m)]
            net = sum((a if dr == D else -a) for (_, _, _, a, _, dr, _, _) in lines)
            opening = closing[m] - DELTA.get((card, m), 0) - net
            res[m] = (opening, closing[m], lines)
            if (m - 1) in months: closing[m - 1] = opening
            elif card == 'atlas' and m == 12: closing[10] = opening - ATLAS_GAP
        for m in months:
            opening, pclose, lines = res[m]
            pend = d(2026, m, day)
            pstart = d(2026, m - 1, day) + dt.timedelta(days=1)
            sid = f"stmt-{card}-2026{m:02d}"
            ls = []
            for i, (lid, (lm, ld), title, amt, cat, dr, link, prov) in enumerate(lines):
                ls.append(dict(id=lid or f"ln-{card}-{m:02d}-{i+1:02d}", statementId=sid, cardId=f"card-{card}",
                               date=d(2026, lm, ld), title=title, amountMinor=amt * 100, direction=dr, category=cat,
                               provenance=prov, sourceRef=f"p{1 + i // 8} · line {1 + i % 8}", linkedLineId=link))
            stmts.append(dict(id=sid, cardId=f"card-{card}", periodStart=pstart, periodEnd=pend,
                              dueDate=pend + dt.timedelta(days=21), openingMinor=opening * 100,
                              printedClosingMinor=pclose * 100, sourceId=f"src-{card}-{m:02d}26", provenance='demo', lines=ls))
    return stmts


# ---------- reference implementation of the contract ----------
def mi(x): return x.year * 12 + x.month


def reconcile(all_stmts):
    out = {}
    by = defaultdict(list)
    for s in all_stmts: by[s['cardId']].append(s)
    for ss in by.values():
        ss.sort(key=lambda s: s['periodEnd'])
        prev = None
        for s in ss:
            deb = sum(l['amountMinor'] for l in s['lines'] if l['direction'] == D)
            cred = sum(l['amountMinor'] for l in s['lines'] if l['direction'] == C)
            computed = s['openingMinor'] + deb - cred
            diff = s['printedClosingMinor'] - computed
            missing = 0; opening_diff = None; gap_diff = None
            if prev:
                missing = mi(s['periodEnd']) - mi(prev['periodEnd']) - 1
                od = s['openingMinor'] - prev['printedClosingMinor']
                if missing == 0: opening_diff = od
                else: gap_diff = od
            est = sum(1 for l in s['lines'] if l['provenance'] in ('estimated', 'unknown'))
            conds = [('mismatch', diff != 0), ('missingStatement', missing > 0),
                     ('continuityBreak', opening_diff not in (None, 0)), ('estimated', est > 0)]
            status = next((k for k, c in conds if c), 'reconciled')
            out[s['id']] = dict(status=status, computedClosingMinor=computed, printedClosingMinor=s['printedClosingMinor'],
                                differenceMinor=diff, openingDifferenceMinor=opening_diff, missingMonthsBefore=missing,
                                gapDifferenceMinor=gap_diff, estimatedLineCount=est)
            prev = s
    return out


def dedupe(stmts):
    seen = {}; kept = []; dups = []
    for s in sorted(stmts, key=lambda s: (s['periodEnd'], s['id'])):
        for l in s['lines']:
            key = (l['cardId'], l['date'], l['amountMinor'], l['category'], ' '.join(l['title'].lower().split()))
            if key in seen and seen[key] != s['id']: dups.append(l['id'])
            else: seen[key] = s['id']; kept.append(dict(l, statementDate=s['periodEnd']))
    return kept, dups


def aggregate(stmts, start=None, end=None, card=None):
    kept, dups = dedupe(stmts)
    # Charges are attributed to the statement they were billed on (statement date), not the transaction date.
    sel = [l for l in kept if (start is None or start <= l['statementDate'] < end) and (card is None or l['cardId'] == card)]
    g = defaultdict(int); cat = defaultdict(int); bycard = defaultdict(lambda: defaultdict(int)); pay = purch = 0
    for l in sel:
        gr = CHARGE_GROUP.get(l['category'])
        if gr:
            g[gr] += l['amountMinor']; cat[l['category']] += l['amountMinor']; bycard[l['cardId']][gr] += l['amountMinor']
        if l['category'] == 'payment': pay += l['amountMinor']
        if l['category'] == 'purchase': purch += l['amountMinor']
    net = g['interest'] + g['fees'] + g['taxes'] - g['reversals']
    return dict(interestMinor=g['interest'], feesMinor=g['fees'], taxesMinor=g['taxes'], reversalsMinor=g['reversals'],
                netMinor=net, confirmedPaymentsMinor=pay, purchasesMinor=purch, duplicatesExcluded=len(dups),
                byCategoryMinor=dict(sorted(cat.items())),
                byCardNetMinor={c: v['interest'] + v['fees'] + v['taxes'] - v['reversals'] for c, v in sorted(bycard.items())})


def swift(stmts):
    dd = lambda x: f"date({x.year}, {x.month}, {x.day})"
    out = ["// GENERATED by tools/gen_demo_statements.py. Do not edit by hand.",
           "// Fictional demo statements. Printed totals are stored as originals and never derived from the lines.",
           "import Foundation", "", "extension DemoSeed {", "    static func statements() -> [Statement] {",
           "        func L(_ id: String, _ stmt: String, _ card: String, _ d: Date, _ title: String, _ rupees: Int64,",
           "               _ cat: StatementCategory, _ dir: LineDirection, _ ref: String, link: String? = nil, prov: Provenance = .demo) -> StatementLine {",
           "            StatementLine(id: id, statementID: stmt, cardID: card, date: d, title: title, amount: .rupees(rupees), direction: dir,",
           "                          category: cat, provenance: prov, sourceRef: ref, linkedLineID: link)", "        }",
           "        func S(_ id: String, _ card: String, _ start: Date, _ end: Date, _ due: Date, _ open: Int64, _ close: Int64,",
           "               _ src: String, _ lines: [StatementLine]) -> Statement {",
           "            Statement(id: id, cardID: card, periodStart: start, periodEnd: end, dueDate: due, openingBalance: .rupees(open),",
           "                      printedClosingBalance: .rupees(close), sourceID: src, provenance: .demo, lines: lines)", "        }",
           "        return ["]
    for s in sorted(stmts, key=lambda s: (s['cardId'], s['periodEnd'])):
        out.append(f"            S(\"{s['id']}\", \"{s['cardId']}\", {dd(s['periodStart'])}, {dd(s['periodEnd'])}, {dd(s['dueDate'])}, "
                   f"{s['openingMinor'] // 100}, {s['printedClosingMinor'] // 100}, \"{s['sourceId']}\", [")
        for l in s['lines']:
            link = f", link: \"{l['linkedLineId']}\"" if l['linkedLineId'] else ""
            prov = f", prov: .{l['provenance']}" if l['provenance'] != 'demo' else ""
            out.append(f"                L(\"{l['id']}\", \"{s['id']}\", \"{s['cardId']}\", {dd(l['date'])}, \"{l['title']}\", "
                       f"{l['amountMinor'] // 100}, .{l['category']}, .{l['direction']}, \"{l['sourceRef']}\"{link}{prov}),")
        out.append("            ]),")
    return "\n".join(out + ["        ]", "    }", "}", ""])


if __name__ == '__main__':
    st = build(); rec = reconcile(st)
    open(os.path.join(ROOT, 'MonLume/Data/Demo/DemoStatements.swift'), 'w').write(swift(st))
    iso = lambda x: x.isoformat()
    gs = [dict(s, periodStart=iso(s['periodStart']), periodEnd=iso(s['periodEnd']), dueDate=iso(s['dueDate']),
               lines=[dict(l, date=iso(l['date'])) for l in s['lines']]) for s in st]
    json.dump(dict(currency='INR', statements=gs), open(os.path.join(REPO, 'contracts/fixtures/golden-statements.json'), 'w'), indent=2)
    exp = dict(reconciliation=rec, lifetime=aggregate(st), dec2026=aggregate(st, d(2026, 12, 1), d(2027, 1, 1)),
               nov2026=aggregate(st, d(2026, 11, 1), d(2026, 12, 1)), q4_2026=aggregate(st, d(2026, 10, 1), d(2027, 1, 1)),
               aurora_lifetime=aggregate(st, card='card-aurora'))
    json.dump(exp, open(os.path.join(REPO, 'contracts/fixtures/golden-expected.json'), 'w'), indent=2)
    for k, v in exp.items():
        if k != 'reconciliation':
            print(k, {kk: vv // 100 if kk.endswith('Minor') else vv for kk, vv in v.items() if not isinstance(vv, dict)})
    for sid, r in sorted(rec.items()):
        print(sid, r['status'], 'diff', r['differenceMinor'] // 100, 'open', None if r['openingDifferenceMinor'] is None else r['openingDifferenceMinor'] // 100,
              'missing', r['missingMonthsBefore'], 'gap', None if r['gapDifferenceMinor'] is None else r['gapDifferenceMinor'] // 100)
    assert exp['dec2026']['netMinor'] == 2846000, exp['dec2026']['netMinor']
    print('Dec 2026 net charges tie to the seed ledger (28,460).')
