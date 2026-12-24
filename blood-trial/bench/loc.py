#!/usr/bin/env python3
"""Lines of code of the features that exist on both sides. `loc.py` prints a table; run.py stores it.

The rule: a line counts if something is left after removing white space and whole-line comments
(`#` in Ruby, `//` and `///` in Blood). SQL inside a Ruby or Blood file counts: it is part of the
feature. Test files are counted apart. Not counted: benchmarks (`bench.blood`), manifests
(`package.blood`), Ruby's schema and callers (controllers, views, jobs), Blood's `spec/`, fixtures and
the oracle scripts in `tools/`.

The two columns are not the same features line for line. Some Ruby files do more than the port (a
model's associations, scopes and callbacks) and some Blood packages do more than the listed files
(typed failures, services that replace the database, checks PostgreSQL does for Rails).
"""
import glob, json, os, sys

BLOOD = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ROOT = os.path.dirname(BLOOD)
M, T = "app/models/", "test/models/"

# feature: (Ruby files, Ruby tests, Blood packages)
FEATURES = {
    "balance calculators": ([M + f"balance/{f}.rb" for f in ("base_calculator", "forward_calculator", "reverse_calculator", "sync_cache")],
                            [T + "balance/forward_calculator_test.rb", T + "balance/reverse_calculator_test.rb"], ["balance"]),
    "holdings": ([M + "holding.rb"] + [M + f"holding/{f}.rb" for f in ("forward_calculator", "reverse_calculator", "portfolio_cache", "portfolio_snapshot", "gapfillable")],
                 [T + "holding_test.rb"] + [T + f"holding/{f}_test.rb" for f in ("forward_calculator", "reverse_calculator", "portfolio_cache", "portfolio_snapshot")], ["holding"]),
    "transfer matching": ([M + "family/auto_transfer_matchable.rb", M + "transfer.rb", M + "transfer/creator.rb", M + "transaction/transferable.rb"],
                          [T + "family/auto_transfer_matchable_test.rb", T + "transfer_test.rb", T + "transfer/creator_test.rb"], ["transfer"]),
    "income statement and categories": ([M + "income_statement.rb", M + "income_statement/*.rb", M + "category.rb"], [T + "income_statement_test.rb"], ["income"]),
    "balance sheet and charts": ([M + "balance_sheet.rb", M + "balance_sheet/*.rb", M + "balance/chart_series_builder.rb", M + "account/chartable.rb"],
                                 [T + "balance_sheet_test.rb", T + "balance/chart_series_builder_test.rb"], ["sheet"]),
    "budgets": ([M + "budget.rb", M + "budget_category.rb"], [T + "budget_test.rb"], ["budget"]),
    "transaction search": ([M + "transaction/search.rb", M + "entry_search.rb"], [T + "transaction/search_test.rb"], ["search"]),
    "rules": ([M + "rule.rb", M + "rule/**/*.rb"], [T + "rule_test.rb", T + "rule/*_test.rb"], ["rules"]),
    "CSV import": ([M + "import.rb", M + "transaction_import.rb", M + "trade_import.rb", M + "account_import.rb", M + "mint_import.rb", M + "import/*.rb"],
                   [T + "transaction_import_test.rb", T + "trade_import_test.rb", T + "account_import_test.rb"], ["csvimport"]),
    "materializers": ([M + "balance/materializer.rb", M + "holding/materializer.rb", M + "account/syncer.rb"],
                      [T + "balance/materializer_test.rb", T + "holding/materializer_test.rb"], ["store"]),
    "money, periods, series (shared)": (["lib/money.rb", "lib/money/*.rb", M + "period.rb", M + "series.rb", M + "trend.rb"],
                                        ["test/lib/money_test.rb", "test/lib/money/*_test.rb"], ["money", "series"]),
}


def is_code(line, comment):
    s = line.strip()
    return bool(s) and not s.startswith(comment)


def count(paths, comment):
    code = total = 0
    for p in paths:
        lines = open(p, encoding="utf-8").read().splitlines()
        total += len(lines)
        code += sum(is_code(l, comment) for l in lines)
    return {"code": code, "all": total, "files": len(paths)}


def ruby(patterns):
    found = []
    for pattern in patterns:
        files = sorted(glob.glob(os.path.join(ROOT, pattern), recursive=True))
        if not files:
            sys.exit(f"loc: nothing matches {pattern}")
        found += files
    return count(sorted(set(found)), "#")


def blood(packages, tests):
    found = []
    for package in packages:
        for p in sorted(glob.glob(os.path.join(BLOOD, package, "**/*.blood"), recursive=True)):
            name = os.path.basename(p)
            if "/.blood/" in p or name in ("package.blood", "bench.blood"):
                continue
            if name.endswith("_tests.blood") == tests:
                found.append(p)
    return count(found, "//")


def measure():
    rows = []
    for name, (code, tests, packages) in FEATURES.items():
        rows.append({"feature": name, "ruby": ruby(code), "ruby_tests": ruby(tests), "blood": blood(packages, False), "blood_tests": blood(packages, True), "packages": packages})
    return rows


if __name__ == "__main__":
    json.dump(measure(), sys.stdout, indent=1)
    print()
