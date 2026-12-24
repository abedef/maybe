# Rules

Source: `app/models/rule.rb`, everything under `app/models/rule/`, `app/models/transaction/ruleable.rb`, `app/models/concerns/enrichable.rb`. Fixtures: `fixtures/rules.json` (from the Ruby tests), `fixtures/rules_oracle.json` (from running Rails).

A rule belongs to a family. It has conditions, which pick transactions, and actions, which change them.

## Inputs (plain values in the port)

- **Rule**: family, resource type (only `transaction` runs), name, effective date or none, `active`, conditions, actions. All types, operators and values are stored as text.
- **Condition**: type, operator, value; or type `compound` with sub-conditions.
- **Transactions**, joined with their entry, account and merchant: id, family, account status, date, amount (`numeric(19,4)`), name, category, merchant, tags, and two sets of locks: the transaction's `locked_attributes` and the entry's.
- **The family's records**: categories, tags, merchants it made, merchants its transactions use.
- **Whether an AI provider is configured** (`OPENAI_ACCESS_TOKEN` or a setting).
- **Today**, only to save a new name (see "Setting a name").

## Where Ruby touches the outside

| What | Where | In the port |
|---|---|---|
| Query for matching transactions, once per action | `Rule#matching_resources_scope` | a function over a list |
| `find_by_id` of a category, tag, merchant | `SetTransaction*#execute` | `Catalog` |
| Writes to `transactions`, `taggings`, `entries`, `data_enrichments` | `enrich_attribute` | `Change` values |
| Jobs `AutoCategorizeJob`, `AutoDetectMerchantsJob` | the AI executors | `AiBatch` values |
| Clock | `Entry.min_supported_date`, in a validation | `balance.Calendar` |
| Clock | `lock_attr!` stores the time; nothing reads it | not kept |
| Is there an AI provider | `Provider::Registry` | `Catalog.has_ai` |

No network call is made by the code ported here.

## Matching

A transaction matches when all of these hold:

- it belongs to the rule's family;
- its account is `active` or `draft`;
- the rule has no effective date, or the transaction's date is on or after it;
- every condition holds.

No conditions means every such transaction.

| Condition | Operators | Holds when |
|---|---|---|
| `transaction_name` | `like` | lower(name) contains lower(value). `%`, `_` and `\` in the value stand for themselves |
| | `=` | name and value are the same bytes. Letter case counts |
| `transaction_amount` | `>` `>=` `<` `<=` `=` | the **absolute** amount compares so with the value. The currency plays no part |
| `transaction_merchant` | `=` | the transaction's merchant has this id. No merchant never matches |
| `compound` | `or` | some sub-condition holds, or there are none |
| | anything else | all sub-conditions hold |

`lower` is PostgreSQL's: one character to one, by the C library's table for the database's locale. `İ` becomes `i`, `ẞ` becomes `ß`, the Kelvin sign becomes `k`, `Σ` becomes `σ` and never `ς`. Accents count, and text is not normalized.

### The value of an amount condition

Read with Ruby's `String#to_d`: leading spaces, a sign, digits with single `_` between them, a fraction, an exponent marked `e` or `d`. Reading stops at the first character that does not fit. `50 USD` is 50, `1,234.56` is **1**, `$50` and `abc` are **0**.

- It is compared exactly, whatever its length: 49.99995 is not 50.
- A negative number is below every amount.
- `NaN`, `Infinity` and `-Infinity`, alone between spaces and in this letter case, are numbers. NaN sorts above everything. An exponent beyond 64 bits is infinite, or zero when negative.
- PostgreSQL refuses a number with more than 131,072 digits before the point or 16,383 after it.

### Ids

PostgreSQL reads the merchant id: either letter case, in braces or not, a hyphen allowed after each four digits but the last. Anything else fails the query, also when no transaction could match.

### What fails, and in which order

1. The resource type is not `transaction`: `Unsupported resource type: x`.
2. A condition of an unknown type, anywhere in the tree: `Unsupported condition type: x`.
3. An operator the condition does not have: `Unsupported operator: x for type: text|number|select`. `like` on an amount ends in a `NoMethodError` at the same point.
4. For an action: its type is unknown, or it is an AI action and there is no provider: `Unsupported action type: x`.
5. When the query runs: a merchant value that is no id, a number PostgreSQL refuses; of several, the first in the list. A value that never gets into the query is not checked, and Rails shortens an `or`: when one part of it is, as SQL, also a condition the query has already (one listed before it, or part of an `and` before it), the whole `or` is left out. The transactions found are the same, but a bad value in another part of that `or` then goes unnoticed. `name like whole` and (`name like whole` or `merchant = nope`) runs; with the two conditions the other way round it fails.

## Applying

```
for action in rule.actions:
  check 1 to 4
  stop here if it sets a merchant that does not exist or a blank name
  found = matching transactions, by the data as it is NOW
  for t in found:
    skip if the first lock is set, unless ignore_attribute_locks
    fail if the category or tag does not exist
    skip if the second lock is set
    skip if t has the value already (never for tags)
    write the value, record the enrichment
```

| Action | First lock (in the query) | Second lock (at the write) | Records |
|---|---|---|---|
| `set_transaction_category` | transaction `category_id` | the same | `category_id` on the transaction |
| `set_transaction_tags` | transaction `tag_ids` | the same | `tag_ids` on the transaction |
| `set_transaction_merchant` | transaction `merchant_id` | the same | `merchant_id` on the transaction |
| `set_transaction_name` | **transaction** `name` | **entry** `name` | `name` on the entry |

- An enrichment is one row per record, attribute and source (`rule`), overwritten by the next one.
- Setting a tag replaces all the transaction's tags with that one.
- Ids in values are read by Rails: like PostgreSQL, and with a hyphen after the last digit too. Unreadable means not found.
- A category, tag or merchant has to be the rule's family's. A merchant from a provider can be a condition but not an action.
- Actions are not one database transaction. When one fails, those before it stay.

### Setting a name

The name is written with `Entry#save`, which runs the entry's validations and returns false when one fails. An entry dated on or before the day 30 years ago (28 February for the 29th) is refused: it keeps its name, but **the enrichment is recorded all the same**.

### AI actions

`auto_categorize` and `auto_detect_merchants` take the matching transactions whose `category_id` or `merchant_id` is not locked, `ignore_attribute_locks` or not, sort them by id and queue one job for each 20.

## Validation

All broken rules are listed, each text once, in this order.

| Rule | Message |
|---|---|
| For each condition, its sub-conditions first: blank type, operator, or value (a compound needs no value) | `Conditions condition type can't be blank`, `Conditions operator can't be blank`, `Conditions value can't be blank`; `Conditions sub conditions value can't be blank` one level down, and so on |
| An action without a type | `Actions action type can't be blank` |
| No resource type | `Resource type can't be blank` |
| A compound directly inside a compound | `Compound conditions cannot be nested` |
| No actions | `must have at least one action` |
| Two actions of one type | `Rule cannot have duplicate actions ["a", "a"]`, all types in Ruby's `inspect` form |

Blank is empty or only Unicode white space: the characters with the property White_Space, so U+0085 and U+00A0 but not U+180E, U+200B, U+2060 or U+FEFF. A rule name of only ASCII spaces and NULs is stored as NULL.

## Other questions

- **Title**: `No conditions`, or `If transaction amount > 60` for the first condition; a compound shows its first sub-condition. A merchant is shown by name, and by nothing when no transaction uses it. An empty compound, or a compound in a compound, fails as an unsupported condition. A rule that is not about transactions fails as an unsupported resource, unless it has no conditions.
- **The value of an action** (`value_display`): the name of the record, nothing when there is no such record, and `""` for an action without a list of records. A blank value is `""` before the action's type or the rule's resource is looked at, so it never fails; with a value, an unknown type or resource does.
- **`eligible_for_category_rule?`**: no rule of the family has a `set_transaction_category` action whose value is, as text, this category's id. For a transaction without a category that is a rule whose action has a NULL value.

## Left undefined by Ruby or SQL

- **The order of conditions and actions**: the associations have no `ORDER BY`. It matters for actions (see finding 3) and for which condition the title shows. `conditions.first` on a rule whose conditions are not loaded sorts by their random ids. The port uses list order.
- **The order of transactions** within an action. It changes no result.
- **`lower`** depends on the C library and the locale of the database. The reference is `en_US.utf8` in the `postgres:16` image. It knows none of the 48 pairs of capitals newer than its Unicode tables.
- **A NULL in `locked_attributes`**: the column allows it. The query then skips the transaction, as if everything were locked, and `locked?` raises. The default is `{}` and nothing writes NULL. Not in the fixtures.
- **A lock without a value**: a key whose value is null, false or `""` is a lock for the query, which only looks for the key, and none for `locked?`, which asks for a value. Such an attribute is kept, unless `ignore_attribute_locks` is set: then it is overwritten (seen in a run). The app always stores a time. Not in the fixtures.
- **A NULL date**: the column allows it, the model does not. Such a row would match only a rule without an effective date. Not in the fixtures.

## Found in the Ruby original

Seen in a run unless marked "read".

1. **`ignore_attribute_locks` does not override locks.** It is dropped from the query, but `enrich_attributes` checks `locked?` again. "Apply" in the rules screen passes `true` and still changes no locked field. The one effect is on `name` in the transaction's own locks, which the app never sets.
2. **`active` is ignored.** `Rule#apply` does not look at it (every applied rule in the fixtures is inactive), and `Family::Syncer` applies all of the family's rules (read). A rule that was created and never confirmed runs at the next sync.
3. **An action can hide a transaction from the next one**, because each action asks again. A rule "name contains Whole" with the actions set name, set category renames and never categorizes, unless the actions happen to come in the other order.
4. **A deleted category or tag breaks the rule**: `undefined method 'id' for nil`, as soon as one unlocked transaction matches. A deleted merchant is ignored silently.
5. **A refused name is recorded as an enrichment** (see "Setting a name").
6. **Tags are replaced, not added**, and written and recorded again at every sync. A person who removes the last tag gets it back: `tag_ids` is only locked when some tag is left (read).
7. **Amounts typed with a separator or a sign of a currency are misread**: `> 1,000` means over 1, `> $50` means over 0. No message is shown.
8. **A value like `1e9999999999` ends the process**: Rails writes the number out in full. Any member of a family can store one. Seen by making the conversion alone (`"1e9999999999".to_d.to_s`, killed with exit 137), not by running such a rule.
9. **Nothing checks that a condition type, operator or action type exists, that a merchant value is an id, or that an amount is a number.** The rule is saved and the job fails later.
10. **`like` on an amount** raises `NoMethodError` instead of `UnsupportedOperatorError`: the value is escaped before the operator is checked.
11. **Amounts are compared without currency** (read). 100 JPY and 100 EUR both pass `> 60`.
12. **`belongs_to :rule, optional: -> { ... }`** makes the rule always optional: the block is never called, only found to be there (read). A condition with no rule and no parent is valid.
13. **The minimum length of a rule's name can't fail**: blank names become NULL first.
14. **Whether a bad value is noticed can depend on the order of conditions**, because Rails leaves parts of an `or` out of the query (see "What fails").
15. **Removing a transaction's category from its menu can fail** (read): `TransactionCategoriesController` asks `eligible_for_category_rule?` and then for the name of a category that is nil. `TransactionsController` checks for one first.
16. **The rules list shows nothing for a new name**: `value_display` is empty for an action without a list of options.
