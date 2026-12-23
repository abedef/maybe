# Inputs of the oracle layer of the CSV import fixtures (see import.rb). Inputs only: what the
# app answers is recorded by running it. The generated groups use a fixed seed, so running the
# tool again gives the same cases.
module ImportOracleCases
  module_function

  TODAY = "2025-06-15"
  NUMBER_FORMATS = [ "1,234.56", "1.234,56", "1 234,56", "1,234" ]
  DATE_FORMATS = %w[%m-%d-%Y %d.%m.%Y %d-%m-%Y %Y-%m-%d %d/%m/%Y %Y/%m/%d %m/%d/%Y %e/%m/%Y %Y.%m.%d]
  LABELS = {
    "date" => "date", "amount" => "amount", "name" => "name", "category" => "category", "tags" => "tags",
    "account" => "account", "notes" => "notes", "currency" => "currency", "entity_type" => "type"
  }
  TRADE_LABELS = {
    "date" => "date", "ticker" => "ticker", "qty" => "qty", "price" => "price", "currency" => "currency",
    "account" => "account", "name" => "name", "exchange_operating_mic" => "mic"
  }
  ACCOUNT_LABELS = { "entity_type" => "type", "name" => "name", "amount" => "amount", "currency" => "currency" }
  MINT_LABELS = {
    "date" => "Date", "amount" => "Amount", "name" => "Description", "currency" => "Currency", "account" => "Account Name",
    "category" => "Category", "tags" => "Labels", "notes" => "Notes", "entity_type" => "Transaction Type"
  }

  def all
    parse_cases + sanitize_cases + amount_text_cases + date_cases + row_cases + column_cases + import_cases + publish_cases + second_cases
  end

  def group(prefix, op, list)
    list.each_with_index.map do |(name, input), i|
      { "id" => format("%s-%03d", prefix, i + 1), "name" => name, "source" => "tools/oracle/import_cases.rb", "op" => op, "input" => input }
    end
  end

  def parse_cases
    named = {
      "empty text" => "", "only whitespace" => " \r\n\t ", "headers only" => "a,b", "headers and a line end" => "a,b\n",
      "one row" => "a,b\n1,2", "no line end anywhere but one row" => "a",
      "crlf" => "a,b\r\n1,2\r\n3,4\r\n", "cr" => "a,b\r1,2\r3,4", "lf then crlf" => "a,b\n1,2\r\n3,4", "crlf then lf" => "a,b\r\n1,2\n3,4",
      "crlf then cr" => "a,b\r\n1,2\r3,4", "cr then lf" => "a\rb\nc", "cr cr lf" => "a\r\r\nb",
      "line end inside the header decides the separator" => "\"a\nb\",c\r\n1,2",
      "quoted crlf in an lf file" => "a,b\n\"1\r\n2\",3\n", "quoted lf in a crlf file" => "a,b\r\n\"1\n2\",3\r\n",
      "blank line between rows" => "a,b\n1,2\n\n3,4", "two blank lines" => "a\n1\n\n\n2", "line of spaces" => "a,b\n1,2\n   \n3,4",
      "blank crlf line" => "a,b\r\n\r\n3,4", "short row" => "a,b,c\n1", "long row" => "a,b\n1,2,3,4",
      "only the first row is long" => "a,b\n1,2,3\n4,5", "only a later row is long" => "a,b\n1,2\n3,4,5",
      "empty and quoted empty" => "a,b,c\n,\"\",", "separators only" => "a,b,c\n,,", "spaces around cells" => "a,b\n 1 ,\t2 ",
      "spaces around headers" => "a , b\n1,2", "cells of spaces" => "a,b\n  ,\"  \"", "spaces inside quotes" => "a,b\n\" 1 \",2",
      "quoted separator" => "a,b\n\"1,2\",3", "escaped quotes" => "a,b\n\"say \"\"hi\"\"\",3", "only escaped quotes" => "a\n\"\"\"\"",
      "text after a quoted cell" => "a,b\n\"x\"y,2", "text after an escaped quoted cell" => "a,b\n\"x\"\"z\"y,2",
      "separator inside text after a quoted cell" => "a,b,c\n\"x\"y\"z,w\",2", "four quotes then text" => "a\n\"\"\"\"x", "two quotes then text" => "a\n\"\"x",
      "space after a quoted cell" => "a,b\n\"x\" ,2", "space before a quoted cell" => "a,b,c\n \"x,y\",2", "quote inside a cell" => "a,b\nx\"y,2",
      "inch mark at the end" => "a,b\nTV 55\",2", "unclosed quote" => "a,b\n\"x,2\n3,4", "unclosed quote on the last row" => "a,b\n1,2\n3,\"",
      "quoted cell then wrong line end" => "a\r\n\"x\"\ny", "quoted header" => "\"a\",\"b\"\n1,2", "duplicate headers" => "a,a\n1,2",
      "empty header" => "a,,c\n1,2,3", "quoted empty header" => "a,\"\",c\n1,2,3", "trailing separator in the header" => "a,b,\n1,2,3",
      "byte order mark" => "\uFEFFa,b\n1,2", "accents" => "café,naïve\nœuf,\"ü,ß\"", "emoji" => "a\n\u{1F600}", "no-break space is not trimmed" => "a\n\u00A01\u00A0",
      "leading and trailing nulls" => "\u0000a,b\n1,2\u0000", "null in a cell" => "a,b\n\u0000 1,2 \u0000\n3,4", "vertical tab and form feed" => "a,b\n\v1\f,2\n3,4",
      "semicolons in a comma file" => "a;b\n1;2"
    }.map { |name, csv| [ name, { "csv" => csv, "col_sep" => "," } ] }
    semicolon = {
      "semicolon file" => "a;b\n1,5;2", "commas in a semicolon file" => "a,b\n1,2", "quoted semicolon" => "a;b\n\"1;2\";3", "empty semicolon cells" => "a;b\n;"
    }.map { |name, csv| [ name, { "csv" => csv, "col_sep" => ";" } ] }
    random = Random.new(20251223)
    alphabet = [ "a", "b", "1", ",", ",", ";", "\"", "\"", "\n", "\n", "\r\n", "\r", " ", "é" ]
    generated = (1..260).map do |i|
      # Most texts use one line ending, so that fewer than half are refused for mixing them.
      letters = i % 4 == 0 ? alphabet : alphabet.reject { |c| c.include?("\r") }
      csv = Array.new(random.rand(4..18)) { letters[random.rand(letters.size)] }.join
      [ "generated text #{i}", { "csv" => csv, "col_sep" => i % 5 == 0 ? ";" : "," } ]
    end
    group("parse", "parse", named + semicolon + generated)
  end

  def sanitize_cases
    values = [
      nil, "", " ", "0", "-0", "007", "1234", "-1234", "1,234", "1.234", "1,234.56", "1.234,56", "1 234,56", "1234.56", "1234,56", "-1,234.56", "- 5",
      "$1,234.56", "-$5.00", "$-5.00", "1.234,56 €", "€ 5,5", "(45.99)", "45.99-", "+45.99", "1e5", "1E-2", ".5", "-.5", ",5", "5.", "5,", "1.2.3", "1,2,3",
      "1,,234", "1\u00A0234,56", "1\u202F234,56", "1'234.56", "1_000", "USD 12.30", "12.30CR", "abc", "--5", "5-3", "\u22125", "٣", " 12.5 ", "1\t234,5",
      "12345678901234567890.123456789", "0.0000000001", "1.005", "NaN", "%50"
    ]
    fixed = values.flat_map { |v| NUMBER_FORMATS.map { |f| [ "#{v.inspect} as #{f}", { "number_format" => f, "value" => v } ] } }
    random = Random.new(7)
    alphabet = [ "0", "1", "2", "9", "5", ",", ".", " ", "-", "$", "x" ]
    generated = (1..120).map do |i|
      text = Array.new(random.rand(1..9)) { alphabet[random.rand(alphabet.size)] }.join
      format = NUMBER_FORMATS[i % 4]
      [ "generated #{text.inspect} as #{format}", { "number_format" => format, "value" => text } ]
    end
    group("sanitize", "sanitize", fixed + generated)
  end

  def amount_text_cases
    fixed = [
      "", " ", "0", "-0", "-0.0", "10", "+10", "-10.50", "1.", "1.e2", ".5", "-.5", "5e2", "5E+2", "5e-2", "5e", "5e+", "1_000", "1__000", "_1", "1_", "1_.5", "1._5", "1.5_0",
      "1,000", "$5", "5 USD", " 5", "5 ", " 5 ", "\n5\n", "- 5", "--5", "0x1A", "-0x1A", "+0x1A", "0b11", "0o17", "017", "1d3", "1.2.3", "abc", "\u00A0", "\u00A05",
      "0.1", "123456789012345.6789", "1.00005", "1e2_0", "5e2.5", "e5", "."
    ].map { |t| [ "amount #{t.inspect}", { "text" => t } ] }
    random = Random.new(11)
    alphabet = [ "0", "1", "7", "_", ".", "e", "E", "+", "-", " ", "x" ]
    generated = (1..150).map do
      text = Array.new(random.rand(1..7)) { alphabet[random.rand(alphabet.size)] }.join
      # Keep exponents to one digit: a decimal here holds about 28 digits.
      text = text.gsub(/([eE][+-]?_?\d)[\d_]+/, '\1')
      [ "generated amount #{text.inspect}", { "text" => text } ]
    end
    group("amount", "amount_text", fixed + generated)
  end

  def date_cases
    cases = []
    DATE_FORMATS.each do |f|
      date = Date.new(2024, 2, 5)
      cases << [ "written in #{f}", { "date_format" => f, "text" => date.strftime(f) } ]
      cases << [ "without zero padding in #{f}", { "date_format" => f, "text" => f.gsub("%m", "2").gsub(/%[de]/, "5").gsub("%Y", "2024") } ]
      cases << [ "two-digit year in #{f}", { "date_format" => f, "text" => f.gsub("%m", "02").gsub(/%[de]/, "05").gsub("%Y", "24") } ]
      cases << [ "iso text read as #{f}", { "date_format" => f, "text" => "2024-02-05" } ]
      cases << [ "29 February 2023 in #{f}", { "date_format" => f, "text" => f.gsub("%m", "02").gsub(/%[de]/, "29").gsub("%Y", "2023") } ]
      cases << [ "a character left over in #{f}", { "date_format" => f, "text" => date.strftime(f) + "x" } ]
      cases << [ "one digit too many in #{f}", { "date_format" => f, "text" => date.strftime(f) + "0" } ]
    end
    us = "%m/%d/%Y"
    [
      "", " ", "01/31/2024", "04/31/2024", "13/01/2024", "00/10/2024", "01/00/2024", "01/32/2024", "02/29/2024", "02/30/2024", " 1/ 5/2024", "1/5/2024", "01/ 5/2024", "001/05/2024",
      "01/05/+2024", "01/05/-2024", "01/05/ 2024", "01/05/2024 ", "\t01/05/2024", "01-05-2024", "01/05", "01/05/", "01//2024", "01/05/02024", "01/05/20240", "Jan 5, 2024",
      "10/04/1582", "10/10/1582", "10/15/1582", "02/29/1500", "02/29/1700", "01/01/0000", "01/01/99999999999999999999", "01/05/2024T00:00", "01/05/２０２４", "é1/05/2024", "1/2/3/4"
    ].each { |t| cases << [ "#{t.inspect} as #{us}", { "date_format" => us, "text" => t } ] }
    [
      [ "2025-06-15", %w[2025-06-15 2025-06-16 2025-06-14 1995-06-15 1995-06-14 1995-06-16] ],
      [ "2024-02-29", %w[1994-02-28 1994-02-27 1994-03-01 2024-02-29 2024-03-01] ],
      [ "2026-02-28", %w[1996-02-28 1996-02-27 1996-02-29] ],
      [ "2025-12-31", %w[2025-12-31 2026-01-01 1995-12-31 1995-12-30] ]
    ].each do |today, dates|
      dates.each { |d| cases << [ "#{d} on #{today}", { "date_format" => "%Y-%m-%d", "text" => d, "today" => today } ] }
    end
    [ [ "%Y%m%d", "20240205" ], [ "%Y%m%d", "2024025" ], [ "%Y%m%d", "202402051" ], [ "%d%m%Y", "05022024" ], [ "%d %m %Y", "05  02 2024" ], [ "%d %m %Y", "05022024" ],
      [ "%m/%d/%Y ", "02/05/2024" ], [ "%m/%d/%Y%%", "02/05/2024%" ], [ "%m/%d/%Y%%", "02/05/20240%" ],
      [ "%d/%m/%Y", " 15/02/2024" ], [ "%d/%m/%Y", " 5/02/2024" ] ].each do |f, t|
      cases << [ "#{t.inspect} as #{f.inspect}", { "date_format" => f, "text" => t } ]
    end
    random = Random.new(23)
    alphabet = [ "0", "1", "2", "3", "9", "/", "/", " ", "-" ]
    100.times do |i|
      # A valid date with a few characters replaced, dropped or doubled.
      text = Date.new(1994 + random.rand(32), 1 + random.rand(12), 1 + random.rand(28)).strftime(us)
      random.rand(1..2).times do
        at = random.rand(text.size)
        case random.rand(3)
        when 0 then text[at] = alphabet[random.rand(alphabet.size)]
        when 1 then text.slice!(at)
        else text.insert(at, text[at])
        end
      end
      cases << [ "generated #{text.inspect}", { "date_format" => us, "text" => text } ]
    end
    group("date", "date", cases)
  end

  def row_cases
    ok = { "date" => "01/05/2024", "amount" => "12.5", "currency" => "USD", "name" => "Lunch" }
    trade = { "date" => "01/05/2024", "ticker" => "AAPL", "qty" => "3", "price" => "10.25", "currency" => "USD" }
    cases = []
    [ "inflows_positive", "inflows_negative", nil ].each do |signage|
      [ "12.5", "-12.5", "0", "", "0.00005", "-1234567.891" ].each do |amount|
        cases << [ "transaction #{amount.inspect} with #{signage.inspect}", { "signage_convention" => signage, "row" => ok.merge("amount" => amount) } ]
      end
      [ [ "3", "10.25" ], [ "-3", "10.25" ], [ "0.3333", "0.3333" ], [ "1.5", "-2" ], [ "", "5" ], [ "abc", "5" ] ].each do |qty, price|
        cases << [ "trade #{qty.inspect} at #{price} with #{signage.inspect}", { "type" => "TradeImport", "signage_convention" => signage, "row" => trade.merge("qty" => qty, "price" => price) } ]
      end
    end
    [ [ "credit", "credit" ], [ "credit", "debit" ], [ "credit", "Credit" ], [ "credit", "" ], [ "", "" ], [ nil, "" ], [ nil, nil ] ].each do |inflow, type|
      [ "inflows_positive", nil ].each do |signage|
        cases << [ "type column #{type.inspect}, inflow value #{inflow.inspect}, signage #{signage.inspect}",
                   { "amount_type_strategy" => "custom_column", "amount_type_inflow_value" => inflow, "signage_convention" => signage, "row" => ok.merge("entity_type" => type) } ]
      end
    end
    [ "USD", "usd", "Eur", "XXX", "US", "", " ", "\u00A0", "USD ", "$", "US Dollar", "BTC", "éur" ].each do |c|
      cases << [ "currency #{c.inspect}", { "row" => ok.merge("currency" => c) } ]
    end
    cases << [ "currency nil", { "row" => ok.merge("currency" => nil) } ]
    cases << [ "everything wrong at once", { "row" => { "date" => "nope", "amount" => "x", "currency" => "??", "name" => "" } } ]
    cases << [ "everything missing", { "row" => {} } ]
    cases << [ "trade with everything missing", { "type" => "TradeImport", "row" => {} } ]
    cases << [ "trade with an amount that is no number", { "type" => "TradeImport", "row" => trade.merge("amount" => "x") } ]
    cases << [ "account with everything missing", { "type" => "AccountImport", "row" => {} } ]
    cases << [ "account with a bad date", { "type" => "AccountImport", "row" => { "name" => "A", "amount" => "1", "currency" => "USD", "date" => "nope" } } ]
    cases << [ "Mint row with everything missing", { "type" => "MintImport", "row" => {} } ]
    cases << [ "account name of a no-break space", { "type" => "AccountImport", "row" => { "name" => "\u00A0", "amount" => "1", "currency" => "USD" } } ]
    cases << [ "transaction with an empty name", { "row" => ok.merge("name" => "") } ]
    [ nil, "", " ", "|", "||", "a", "a|b", " a | b ", "a||b", "a|", "|a", "a| ", " | ", "a|a", "a,b", "\u00A0" ].each do |tags|
      cases << [ "tags #{tags.inspect}", { "row" => ok.merge("tags" => tags) } ]
    end
    group("row", "row", cases)
  end

  def column_cases
    list = %w[TransactionImport TradeImport AccountImport MintImport].flat_map do |type|
      [ nil, "Checking" ].map do |account|
        [ "#{type} #{account ? "into one account" : "with an account column"}", { "type" => type, "account" => account, "catalog" => { "accounts" => [ "Checking" ] } } ]
      end
    end
    group("columns", "columns", list)
  end

  CATALOG = { "accounts" => [ "Checking", "Savings" ], "categories" => [ "Food", "Income" ], "tags" => [ "work", "home" ] }
  FULL_CSV = <<~CSV
    date,amount,name,currency,category,tags,account,notes,type
    01/05/2024,"1,234.56",Salary,EUR,Income,work|new,Checking,first,credit
    01/06/2024,-20.5,Lunch,,food,work,Checking,,debit
    01/07/2024,($3.10),,USD,Food,,Brokerage,"a, b",debit
    01/08/2024,7,Tea,JPY,Food,home|work,Brokerage,,
    01/09/2024,,Nothing,USD,,,,,credit
  CSV

  def import_cases
    base = { "columns" => LABELS, "catalog" => CATALOG }
    cases = []
    cases << [ "a file using every column", base.merge("csv" => FULL_CSV) ]
    cases << [ "the same file into one account", base.merge("csv" => FULL_CSV, "account" => "Savings") ]
    cases << [ "the same file with inflows negative", base.merge("csv" => FULL_CSV, "signage_convention" => "inflows_negative") ]
    cases << [ "the same file with a type column", base.merge("csv" => FULL_CSV, "amount_type_strategy" => "custom_column", "amount_type_inflow_value" => "credit") ]
    cases << [ "a family in another currency", base.merge("csv" => FULL_CSV, "family_currency" => "GBP") ]
    cases << [ "no columns configured", base.merge("columns" => {}, "csv" => "date,amount\n01/05/2024,5") ]
    cases << [ "a label the file does not have", base.merge("columns" => { "date" => "Date", "amount" => "amount" }, "csv" => "date,amount\n01/05/2024,5") ]
    cases << [ "labels do not match headers with spaces", base.merge("csv" => "date, amount\n01/05/2024,5") ]
    cases << [ "a blank label", base.merge("columns" => { "date" => "date", "amount" => "amount", "name" => "" }, "csv" => "date,amount\n01/05/2024,5") ]
    cases << [ "a cell past the headers fills every column with no label", base.merge("columns" => { "date" => "date", "amount" => "amount" }, "csv" => "date,amount\n01/05/2024,5,EUR\n01/06/2024,6") ]
    cases << [ "an empty header fills every column with no label", base.merge("columns" => { "date" => "date", "amount" => "amount" }, "csv" => "date,amount,\n01/05/2024,5,x") ]
    cases << [ "duplicate headers use the first", base.merge("columns" => { "date" => "date", "amount" => "amount" }, "csv" => "date,amount,amount\n01/05/2024,5,6") ]
    cases << [ "two fields from one column", base.merge("columns" => { "date" => "date", "amount" => "amount", "name" => "what", "category" => "what" }, "csv" => "date,amount,what\n01/05/2024,5,Food") ]
    cases << [ "quoted empty cells are not missing", base.merge("csv" => "date,amount,name,currency\n01/05/2024,5,\"\",\"\"\n01/05/2024,5,,\n01/05/2024,5, , ") ]
    cases << [ "blank lines become rows", base.merge("csv" => "date,amount\n01/05/2024,5\n\n01/06/2024,6") ]
    cases << [ "a row shorter than the headers", base.merge("csv" => "date,name,amount\n01/05/2024,x") ]
    cases << [ "headers only", base.merge("csv" => "date,amount\n") ]
    cases << [ "a file that is not CSV", base.merge("csv" => "date,amount\n\"01/05/2024,5") ]
    cases << [ "a byte order mark hides the first column", base.merge("csv" => "\uFEFFdate,amount\n01/05/2024,5") ]
    cases << [ "semicolons and comma decimals", base.merge("col_sep" => ";", "number_format" => "1.234,56", "date_format" => "%d.%m.%Y", "csv" => "date;amount;name\n05.01.2024;-1.234,56;Miete\n31.12.2023;0,5;Zins") ]
    cases << [ "spaces between thousands", base.merge("number_format" => "1 234,56", "date_format" => "%Y-%m-%d", "csv" => "date,amount\n2024-01-05,\"1 234,56\"\n2024-01-05,\"1\u00A0234,56\"\n2024-01-05,\"5,00 kr\"") ]
    cases << [ "whole numbers", base.merge("number_format" => "1,234", "csv" => "date,amount\n01/05/2024,\"1,234\"\n01/05/2024,12.50") ]
    cases << [ "a zero amount of each sign", base.merge("csv" => "date,amount\n01/05/2024,0\n01/05/2024,-0.00") ]
    cases << [ "names with capitals and spaces are different values", base.merge("csv" => "date,amount,category,tags,account\n01/05/2024,1,food,Work,checking\n01/05/2024,1,Food,work,Checking\n01/05/2024,1,\" Food \", work ,Checking") ]
    cases << [ "tags with gaps", base.merge("csv" => "date,amount,tags\n01/05/2024,1,a||b\n01/05/2024,1,|\n01/05/2024,1,|a\n01/05/2024,1,a|a\n01/05/2024,1,") ]
    cases << [ "a family with no accounts", { "columns" => LABELS, "csv" => "date,amount,account\n01/05/2024,1,\n01/05/2024,1,New" } ]
    cases << [ "an account of a no-break space", base.merge("csv" => "date,amount,account,category,tags\n01/05/2024,1,\u00A0,\u00A0,\u00A0") ]
    cases << [ "every row invalid", base.merge("csv" => "date,amount\nx,y\n,\n99/99/9999,5") ]
    cases << [ "dates at both limits", base.merge("csv" => "date,amount\n06/15/1995,1\n06/14/1995,1\n06/15/2025,1\n06/16/2025,1") ]
    cases << [ "a corrected row", base.merge("csv" => "date,amount,category\nbad,1,Food\n01/05/2024,2,Food", "row_edits" => [ { "row" => 0, "set" => { "date" => "01/04/2024", "amount" => "1_0.5", "category" => "Fun" } } ]) ]

    trade = { "type" => "TradeImport", "columns" => TRADE_LABELS, "catalog" => CATALOG }
    trades = "date,ticker,qty,price,currency,account,name,mic\n01/05/2024,AAPL,10,150.25,USD,Checking,Buy,XNAS\n01/06/2024,msft,-2.5,\"1,000.10\",,Broker,,\n01/07/2024,,1,,USD,,x,\n"
    cases << [ "trades", trade.merge("csv" => trades) ]
    cases << [ "trades with inflows negative", trade.merge("csv" => trades, "signage_convention" => "inflows_negative") ]
    cases << [ "trades into one account", trade.merge("csv" => trades, "account" => "Checking") ]

    account = { "type" => "AccountImport", "columns" => ACCOUNT_LABELS, "catalog" => CATALOG }
    accounts = "type,name,amount,currency\nchecking,Main,\"1,000.00\",USD\nCard,Visa,-500.25,\n,Cash,5,EUR\nchecking,,1,USD\nchecking,Zero,,USD\n"
    cases << [ "accounts", account.merge("csv" => accounts) ]
    cases << [ "accounts with a type column that is not configured", account.merge("columns" => ACCOUNT_LABELS.except("entity_type"), "csv" => accounts) ]

    mint = { "type" => "MintImport", "catalog" => CATALOG }
    mint_rows = <<~CSV
      Date,Description,Original Description,Amount,Transaction Type,Category,Account Name,Labels,Notes
      05/01/2023,Grocery,SAFEWAY,78.32,debit,Food,Checking,,
      05/02/2023,Refund,SHELL,-45.67,credit,Gas,Card,,
      05/03/2023,Pay,ACME,2500.00,credit,Income,Checking,Income|work,monthly
      05/04/2023,Typed wrong,X,10,Credit,Food,Card,,
      05/05/2023,No type,X,10,,Food,Card,,
      05/06/2023,Thousands,X,"1,234.56",debit,Food,Card,,
      05/07/2023,Dollar,X,$5.00,credit,Food,Card,,
      05/08/2023,No amount,X,,debit,Food,Card,,
      05/09/2023,No amount in,X,,credit,Food,Card,,
      05/10/2023,,X,.5,debit,,,,
    CSV
    cases << [ "Mint", mint.merge("csv" => mint_rows) ]
    cases << [ "Mint ignores the number format", mint.merge("csv" => mint_rows, "number_format" => "1.234,56") ]
    cases << [ "Mint with an account set", mint.merge("csv" => mint_rows, "account" => "Checking") ]
    cases << [ "Mint with currencies", mint.merge("csv" => "Date,Amount,Account Name,Description,Category,Labels,Currency,Notes,Transaction Type\n01/01/2024,-8.55,Checking,Starbucks,Food,a|b,EUR,x,debit\n04/15/2024,2000,Savings,Pay,Income,,,,credit") ]
    cases << [ "Mint amounts with exponents and long decimals", mint.merge("csv" => "Date,Amount,Transaction Type\n01/01/2024,1e3,credit\n01/01/2024,1.23456789,credit\n01/01/2024,1_000.5,debit\n01/01/2024,abc,credit") ]
    group("import", "import", cases)
  end

  def publish_cases
    base = { "columns" => LABELS, "catalog" => CATALOG, "publish" => true }
    pick = ->(step, key, **how) { { "step" => step, "key" => key }.merge(how.transform_keys(&:to_s)) }
    cases = []
    good = FULL_CSV.lines.first(5).join
    cases << [ "transactions with new records", base.merge("csv" => good) ]
    cases << [ "transactions into one account", base.merge("csv" => good, "account" => "Savings") ]
    cases << [ "transactions with inflows negative", base.merge("csv" => good, "signage_convention" => "inflows_negative", "family_currency" => "EUR") ]
    cases << [ "transactions with a type column", base.merge("csv" => good, "amount_type_strategy" => "custom_column", "amount_type_inflow_value" => "debit", "signage_convention" => nil) ]
    cases << [ "a blank account is not publishable", base.merge("csv" => "date,amount\n01/05/2024,5") ]
    cases << [ "a blank account given a choice", base.merge("csv" => "date,amount\n01/05/2024,5", "choices" => [ pick.("account", "", resource: "Savings") ]) ]
    cases << [ "a new account set to nothing", base.merge("csv" => "date,amount,account\n01/05/2024,5,New", "choices" => [ pick.("account", "New") ]) ]
    cases << [ "a new category set to nothing", base.merge("csv" => "date,amount,account,category,tags\n01/05/2024,5,Checking,Fun,a|work", "choices" => [ pick.("category", "Fun"), pick.("tag", "a") ]) ]
    cases << [ "a new category mapped to an old one", base.merge("csv" => "date,amount,account,category,tags\n01/05/2024,5,Checking,Fun,a", "choices" => [ pick.("category", "Fun", resource: "Food"), pick.("tag", "a", resource: "home") ]) ]
    cases << [ "a blank category mapped to an old one", base.merge("csv" => "date,amount,account\n01/05/2024,5,Checking", "choices" => [ pick.("category", "", resource: "Food"), pick.("tag", "", resource: "home") ]) ]
    cases << [ "an invalid row is not publishable", base.merge("csv" => "date,amount,account\n01/05/2024,,Checking") ]
    cases << [ "headers only is not publishable", base.merge("csv" => "date,amount,account") ]
    cases << [ "an empty name is imported", base.merge("csv" => "date,amount,account,name\n01/05/2024,5,Checking,\"\"") ]
    cases << [ "a date on the oldest day is imported", base.merge("csv" => "date,amount,account\n06/15/1995,5,Checking") ]
    cases << [ "a date one day after the oldest is imported", base.merge("csv" => "date,amount,account\n06/16/1995,5,Checking") ]
    cases << [ "a lower-case currency is kept", base.merge("csv" => "date,amount,account,currency\n01/05/2024,5,Checking,eur") ]
    cases << [ "amounts are stored to four places", base.merge("csv" => "date,amount,account\n01/05/2024,1.00005,Checking\n01/05/2024,1.00015,Checking\n01/05/2024,-1.00005,Checking\n01/05/2024,2.99995,Checking") ]
    cases << [ "the same tag twice", base.merge("csv" => "date,amount,account,tags\n01/05/2024,5,Checking,a|a") ]
    cases << [ "two tags mapped to one", base.merge("csv" => "date,amount,account,tags\n01/05/2024,5,Checking,a|b", "choices" => [ pick.("tag", "a", resource: "home"), pick.("tag", "b", resource: "home") ]) ]
    cases << [ "a tag of separators only", base.merge("csv" => "date,amount,account,tags\n01/05/2024,5,Checking,|") ]

    trade = { "type" => "TradeImport", "columns" => TRADE_LABELS, "catalog" => CATALOG, "publish" => true }
    trades = "date,ticker,qty,price,currency,account,name,mic\n01/05/2024,AAPL,10,150.25,USD,Checking,Buy,XNAS\n01/06/2024,msft,-2.5,\"1,000.10\",,Broker,,\n01/07/2024,X,0.3333,0.3333,EUR,Broker,x,\n"
    cases << [ "trades with a new account", trade.merge("csv" => trades) ]
    cases << [ "trades with inflows negative", trade.merge("csv" => trades, "signage_convention" => "inflows_negative") ]
    cases << [ "trades into one account", trade.merge("csv" => trades, "account" => "Savings") ]
    cases << [ "trade amounts are stored to four places", trade.merge("csv" => "date,ticker,qty,price,account\n01/05/2024,X,0.5,0.0001,Checking\n01/05/2024,X,-0.5,0.0001,Checking\n01/05/2024,X,0.33335,10,Checking") ]
    cases << [ "a trade quantity edited to text", trade.merge("csv" => trades.lines.first(2).join, "row_edits" => [ { "row" => 0, "set" => { "qty" => "ten" } } ]) ]

    account = { "type" => "AccountImport", "columns" => ACCOUNT_LABELS, "catalog" => CATALOG, "publish" => true }
    accounts = "type,name,amount,currency\nchecking,Main,\"1,000.00005\",USD\nCard,Visa,-500.25,\n,Cash,5,EUR\n"
    typed = [ pick.("account_type", "checking", value: "Depository"), pick.("account_type", "Card", value: "CreditCard"), pick.("account_type", "", value: "OtherAsset") ]
    cases << [ "accounts with their types chosen", account.merge("csv" => accounts, "choices" => typed) ]
    cases << [ "accounts with one type not chosen", account.merge("csv" => accounts, "choices" => typed.first(2)) ]
    cases << [ "accounts with inflows positive keep their sign", account.merge("csv" => "type,name,amount\na,Loan,-5", "signage_convention" => "inflows_positive", "choices" => [ pick.("account_type", "a", value: "Loan") ]) ]
    fifty = "type,name,amount\n" + (1..50).map { |i| "a,Account #{i},#{i}\n" }.join
    cases << [ "fifty accounts", account.merge("csv" => fifty, "choices" => [ pick.("account_type", "a", value: "Depository") ]) ]
    cases << [ "fifty-one accounts", account.merge("csv" => fifty + "a,Account 51,51\n", "choices" => [ pick.("account_type", "a", value: "Depository") ]) ]

    mint = { "type" => "MintImport", "catalog" => CATALOG, "publish" => true }
    mint_csv = "Date,Description,Amount,Transaction Type,Category,Account Name,Labels,Notes\n05/01/2023,Grocery,78.32,debit,Food,Checking,,\n05/02/2023,Pay,2500.00,credit,Pay,Card,work|x,n\n05/03/2023,Thousands,\"1,234.56\",debit,Food,Card,,\n"
    cases << [ "Mint", mint.merge("csv" => mint_csv) ]
    cases << [ "Mint ignores its own account", mint.merge("csv" => mint_csv, "account" => "Savings") ]
    cases << [ "Mint with its own account and a blank account", mint.merge("csv" => "Date,Amount,Transaction Type\n05/01/2023,1,debit", "account" => "Savings") ]
    cases << [ "Mint with an empty name", mint.merge("csv" => "Date,Amount,Transaction Type,Account Name,Description\n05/01/2023,1,debit,Checking,\"\"") ]
    cases << [ "Mint with a date on the oldest day", mint.merge("csv" => "Date,Amount,Transaction Type,Account Name\n06/15/1995,1,debit,Checking") ]
    cases << [ "Mint with a date one day after the oldest", mint.merge("csv" => "Date,Amount,Transaction Type,Account Name\n06/16/1995,1,debit,Checking") ]
    cases << [ "the largest amount that can be stored", base.merge("csv" => "date,amount,account\n01/05/2024,999999999999999.9999,Checking") ]
    cases << [ "an amount too large to store", base.merge("csv" => "date,amount,account\n01/05/2024,1000000000000000,Checking") ]
    cases << [ "an amount that rounds up to too large", base.merge("csv" => "date,amount,account\n01/05/2024,-999999999999999.99995,Checking") ]
    cases << [ "a trade amount too large to store", trade.merge("csv" => "date,ticker,qty,price,account\n01/05/2024,X,100000000,100000000,Checking") ]
    cases << [ "a balance too large to store", account.merge("csv" => "type,name,amount\na,Big,1000000000000000", "choices" => [ pick.("account_type", "a", value: "Depository") ]) ]
    group("publish", "import", cases)
  end

  # A second set, chosen by a reviewer to reach what the first left out.
  def second_cases
    second_parse_cases + second_sanitize_cases + second_amount_text_cases + second_date_cases + second_row_cases + second_import_cases + second_publish_cases
  end

  def second_parse_cases
    group("parse2", "parse", {
      "the first line end is past the first 1024 characters" => "#{"h" * 1023}\r\n1\r\n2", "a line end that is split by a read of 1024" => "#{"h" * 1023}\r\n1\n2",
      "a quoted cell across a read of 8192" => "a,b\n#{"x" * 8180},\"one\"\"two\"\n3,4", "a long quoted cell with line ends" => "a,b\n\"#{"line\n" * 900}\",2",
      "a tab is not a separator" => "a\tb\n1\t2", "a quote at the very end" => "a,b\n1,2\"", "a lone quote" => "\"", "two quotes" => "\"\"", "a quoted line end alone" => "a\n\"\n\"",
      "a broken quoted cell with a line end inside" => "a,b\n\"x\ny\"z,2", "quoted nulls and spaces" => "a\n\"\u0000 1 \u0000\"", "a column of nothing" => ",\n,", "a line separator character" => "a\u2028b\n1",
      "one header and wider rows" => "a\n1,2\n1,2,3"
    }.map { |name, csv| [ name, { "csv" => csv, "col_sep" => "," } ] })
  end

  def second_sanitize_cases
    values = [ "\u00005,5\u0000", "\u0000", "5\u00006", "\v5\f", "5\v000", "1\r\n000", "0.0", "-0,00", "-", "--", ".", ",", "-.", "00.00", "1.", "1..2", "1,.2", "\uFF11\uFF12", "1/2", "+5", "5%", "\u20B91,00,000.50" ]
    group("sanitize2", "sanitize", values.flat_map { |v| NUMBER_FORMATS.map { |f| [ "#{v.inspect} in #{f}", { "number_format" => f, "value" => v } ] } })
  end

  def second_amount_text_cases
    texts = [
      "NaN", "Infinity", "-Infinity", "+Infinity", " NaN ", "\tInfinity\n", "NaNx", "NaN5", "-NaN", "nan", "infinity", "Inf", "Infinity 5", "INFINITY",
      "1e+0", "1e-0", "0e5", "-0e5", "1e-10", "9e15", "0.99999999999999999999", "9999999999999999999999999999", "0.0000000000000000000000000001", "00012.50", "+.5", "1.0e1", "1d-3", "1D2", "0x", " 0x1A"
    ]
    group("amount2", "amount_text", texts.map { |t| [ "text #{t.inspect}", { "text" => t } ] })
  end

  def second_date_cases
    cases = []
    [ 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12 ].each do |month|
      last = Date.new(2023, month, -1).day
      [ last, last + 1 ].each { |day| cases << [ "2023-#{month}-#{day} at a month's end", { "date_format" => "%Y-%m-%d", "text" => format("2023-%02d-%02d", month, day) } ] }
    end
    [
      [ "2024-03-30", %w[1994-03-30 1994-03-29 1994-02-28] ], [ "2025-02-28", %w[1995-02-28 1995-02-27 2025-02-28 2025-03-01 2025-02-29] ], [ "2025-03-01", %w[1995-03-01 1995-02-28] ],
      [ "2028-02-29", %w[1998-02-28 1998-02-27 2028-02-29 2028-03-01] ], [ "2030-01-31", %w[2000-01-31 2000-01-30 2000-02-29 2000-02-30] ], [ "2024-01-01", %w[1994-01-01 1993-12-31 2024-01-01 2024-01-02] ],
      [ "2100-03-01", %w[2100-02-28 2100-02-29 2070-03-01 2070-02-28] ]
    ].each do |today, dates|
      dates.each { |d| cases << [ "#{d} when it is #{today}", { "date_format" => "%Y-%m-%d", "text" => d, "today" => today } ] }
    end
    %w[10/05/1582 10/14/1582 10/03/1582].each { |d| cases << [ "#{d} at the change of calendar", { "date_format" => "%m/%d/%Y", "text" => d } ] }
    [
      [ "%Y0%m%d", "202400205" ], [ "%Y0%m%d", "20240205" ], [ "%Y%Y-%m-%d", "20242023-01-05" ], [ "%d/%m/%Y/%d", "05/01/2024/31" ], [ "%m-%Y%d", "01-202405" ], [ "%Y%%%m-%d", "2024%01-05" ],
      [ "%d %m %Y", "5\t1\v2024" ], [ "%d.%m.%Y", "5,1,2024" ], [ "%e/%m/%Y", " 5/1/2024" ], [ "%e/%m/%Y", "  5/1/2024" ], [ "%m/%d/%Y", "1/5/-0001" ], [ "%Y-%m-%d", "+2024-01-05" ], [ "%Y-%m-%d", "2024-1-5 23:59" ]
    ].each { |f, t| cases << [ "#{t.inspect} read as #{f.inspect}", { "date_format" => f, "text" => t } ] }
    group("date2", "date", cases)
  end

  def second_row_cases
    ok = { "date" => "01/05/2024", "amount" => "12.5", "currency" => "USD", "name" => "Lunch" }
    trade = { "date" => "01/05/2024", "ticker" => "AAPL", "qty" => "3", "price" => "10.25", "currency" => "USD" }
    cases = []
    [ "NaN", "Infinity", "-Infinity", "-0", "-0.0", "1e3", "-1_000.5", "5 USD", "0.00000000000000000001", "-999999999999999.99995", "1e15" ].each do |amount|
      [ "inflows_positive", "inflows_negative" ].each { |sign| cases << [ "amount #{amount.inspect} and #{sign}", { "signage_convention" => sign, "row" => ok.merge("amount" => amount) } ] }
    end
    [ [ "NaN", "1" ], [ "1", "Infinity" ], [ "0", "-5" ], [ "-0", "5" ], [ "0.00000001", "0.00000001" ], [ "123456789.12345678", "98765.4321" ], [ "-1.5", "-2.5" ], [ "3 shares", "2.00 USD" ], [ "1e3", "1e-3" ] ].each do |qty, price|
      [ "inflows_positive", "inflows_negative" ].each { |sign| cases << [ "trade of #{qty} at #{price} and #{sign}", { "type" => "TradeImport", "signage_convention" => sign, "row" => trade.merge("qty" => qty, "price" => price) } ] }
    end
    cases << [ "a trade ignores the type column", { "type" => "TradeImport", "amount_type_strategy" => "custom_column", "amount_type_inflow_value" => "in", "signage_convention" => "inflows_positive", "row" => trade.merge("entity_type" => "in") } ]
    [ " credit", "credit ", "CREDIT", "\u00A0", "0" ].each do |type|
      cases << [ "type #{type.inspect} is not credit", { "amount_type_strategy" => "custom_column", "amount_type_inflow_value" => "credit", "row" => ok.merge("entity_type" => type) } ]
    end
    cases << [ "a zero with an inflow type", { "amount_type_strategy" => "custom_column", "amount_type_inflow_value" => "credit", "row" => ok.merge("entity_type" => "credit", "amount" => "0.00") } ]
    [ "KWD", "jpy", "CLF", "XAU", "USDT", "usd\n", "BGN", "0", "ZZZ", "eUR" ].each { |c| cases << [ "currency #{c.inspect} again", { "row" => ok.merge("currency" => c) } ] }
    [ "date", "amount", "name", "ticker", "qty", "price" ].each do |field|
      %w[TransactionImport TradeImport AccountImport MintImport].each { |type| cases << [ "#{type} with #{field} of a tab", { "type" => type, "row" => ok.merge(trade).merge(field => "\t") } ] }
    end
    [ "\u2003", "a|\u00A0", "\u00A0|", "|||a", "a|b|a|b", "a |b| ", "é|É", "a||" ].each { |tags| cases << [ "tags #{tags.inspect} again", { "row" => ok.merge("tags" => tags) } ] }
    group("row2", "row", cases)
  end

  def second_import_cases
    mint = { "type" => "MintImport", "catalog" => CATALOG }
    head = "Date,Description,Amount,Transaction Type,Category,Account Name,Labels,Currency,Notes"
    file = "#{head}\n05/01/2023,A,78.32,debit,Food,Checking,work,EUR,n\n05/02/2023,B,-5,credit,Gas,Card,x,,\n05/03/2023,C,0,credit,,,,,"
    cases = []
    cases << [ "Mint cells that are not numbers", mint.merge("csv" => "#{head}\n05/01/2023,A,NaN,debit,,Checking\n05/01/2023,A,Infinity,credit,,Checking\n05/01/2023,A,-Infinity,debit,,Checking\n05/01/2023,A,NaN USD,debit,,Checking") ]
    cases << [ "Mint with inflows negative", mint.merge("csv" => file, "signage_convention" => "inflows_negative") ]
    cases << [ "Mint with another date format", mint.merge("csv" => file.gsub("05/0", "2023-05-0").gsub("/2023", ""), "date_format" => "%Y-%m-%d") ]
    cases << [ "Mint with other columns", mint.merge("csv" => "When,Sum,What,Transaction Type,Amount\n05/01/2023,7.5,X,credit,1\n05/02/2023,8,Y,debit,2", "columns" => { "date" => "When", "amount" => "Sum", "name" => "What" }) ]
    cases << [ "Mint with columns taken away", mint.merge("csv" => "#{file}\n05/04/2023,D,1,debit,,Card,,,,extra", "columns" => { "currency" => nil, "category" => nil }) ]
    cases << [ "Mint with its type column renamed", mint.merge("csv" => "Date,Amount,Kind\n05/01/2023,7.5,credit", "columns" => { "entity_type" => "Kind" }) ]

    base = { "columns" => LABELS, "catalog" => CATALOG }
    cases << [ "two rows corrected, the later first", base.merge("csv" => "date,amount,category,tags\nx,1,a,p\n01/05/2024,2,b,q\ny,3,c,p", "row_edits" => [ { "row" => 2, "set" => { "date" => "01/06/2024", "category" => "z" } }, { "row" => 0, "set" => { "date" => "01/07/2024", "tags" => "q|r" } } ]) ]
    cases << [ "a correction leaves a value unused", base.merge("csv" => "date,amount,category\n01/05/2024,1,Typo\n01/05/2024,2,Food", "row_edits" => [ { "row" => 0, "set" => { "category" => "Food" } } ]) ]
    cases << [ "values that differ in one letter's case or accent", base.merge("csv" => "date,amount,category,account\n01/05/2024,1,Cafe,checking\n01/05/2024,1,Café,CHECKING\n01/05/2024,1,CAFE,Checking\n01/05/2024,1,Cafe,checking") ]
    cases << [ "a file of many currencies", base.merge("family_currency" => "JPY", "csv" => "date,amount,currency\n01/05/2024,1,USD\n01/05/2024,2,\n01/05/2024,3,kwd\n01/05/2024,4,ZZZ\n01/05/2024,5,€") ]
    cases << [ "a type column with inflow and other values", base.merge("csv" => "date,amount,type\n01/05/2024,-1,in\n01/05/2024,1,in\n01/05/2024,-1,out\n01/05/2024,1,\n01/05/2024,0,in", "amount_type_strategy" => "custom_column", "amount_type_inflow_value" => "in", "signage_convention" => "inflows_negative") ]
    cases << [ "an inflow value and no type column", base.merge("columns" => LABELS.except("entity_type"), "csv" => "date,amount\n01/05/2024,1", "amount_type_strategy" => "custom_column", "amount_type_inflow_value" => "") ]
    group("import2", "import", cases)
  end

  def second_publish_cases
    pick = ->(step, key, **how) { { "step" => step, "key" => key }.merge(how.transform_keys(&:to_s)) }
    base = { "columns" => LABELS, "catalog" => CATALOG, "publish" => true }
    into = base.merge("account" => "Checking")
    rows = ->(amounts) { "date,amount\n" + amounts.map { |a| "01/05/2024,#{a}" }.join("\n") }
    ties = %w[0.00005 -0.00005 0.00004999999999 0.00015 0.00025 -0.00025 2.00005 -2.99995 12.345649999999999999 0.0001 -0.0001 0.00000001 0 -0]
    cases = []
    [ "inflows_positive", "inflows_negative" ].each { |sign| cases << [ "ties and tiny amounts, #{sign}", into.merge("csv" => rows[ties], "signage_convention" => sign) ] }
    cases << [ "the largest amounts of each sign", into.merge("csv" => rows[%w[999999999999999.9999 -999999999999999.9999 999999999999999.99994]]) ]
    cases << [ "the smallest amount too large to store", into.merge("csv" => rows[%w[5 -1000000000000000]]) ]
    cases << [ "a type column decides the sign and rounds alike", into.merge("csv" => "date,amount,type\n01/05/2024,1.00005,in\n01/05/2024,1.00005,out\n01/05/2024,-1.00005,in", "amount_type_strategy" => "custom_column", "amount_type_inflow_value" => "in") ]
    cases << [ "every limit of dates on 29 February", into.merge("today" => "2024-02-29", "csv" => "date,amount\n02/28/1994,1\n03/01/1994,2\n02/29/2024,3") ]
    cases << [ "several currencies into one account", into.merge("csv" => "date,amount,currency\n01/05/2024,1,EUR\n01/05/2024,1,kwd\n01/05/2024,1,", "family_currency" => "GBP") ]
    cases << [ "a blank category and tag set to create", into.merge("csv" => "date,amount\n01/05/2024,1", "choices" => [ pick.("category", "", create: true), pick.("tag", "", create: true) ]) ]
    cases << [ "an account of a no-break space set to create", base.merge("csv" => "date,amount,account\n01/05/2024,1,\u00A0", "choices" => [ pick.("account", "\u00A0", create: true) ]) ]
    cases << [ "a value the rows no longer have is still created", into.merge("csv" => "date,amount\n01/05/2024,1", "choices" => [ pick.("category", "Old", create: true), pick.("tag", "older", create: true) ]) ]
    cases << [ "a category and a tag of one name", into.merge("csv" => "date,amount,category,tags\n01/05/2024,1,Same,Same|same") ]

    trade = { "type" => "TradeImport", "columns" => TRADE_LABELS, "catalog" => CATALOG, "publish" => true, "account" => "Checking" }
    deals = "date,ticker,qty,price,currency\n01/05/2024,A,0.00005,1,USD\n01/05/2024,A,-0.00005,1,EUR\n01/05/2024,B,0.5,0.0001,\n01/05/2024,B,2,0.00005,jpy\n01/05/2024,B,0,7,\n01/05/2024,B,1.2345649999,10.0000001,\n01/05/2024,B,0.0000499999,1,"
    [ "inflows_positive", "inflows_negative" ].each { |sign| cases << [ "trades with ties, #{sign}", trade.merge("csv" => deals, "signage_convention" => sign) ] }
    cases << [ "a quantity too large to store and an amount that is not", trade.merge("csv" => "date,ticker,qty,price\n01/05/2024,A,1000000000000000,0.001") ]
    cases << [ "a price too large to store and an amount that is not", trade.merge("csv" => "date,ticker,qty,price\n01/05/2024,A,0.001,1000000000000000") ]
    cases << [ "a quantity edited to Infinity", trade.merge("csv" => "date,ticker,qty,price\n01/05/2024,A,1,1", "row_edits" => [ { "row" => 0, "set" => { "qty" => "Infinity" } } ]) ]
    cases << [ "a trade on the oldest day with an empty name", trade.merge("csv" => "date,ticker,qty,price,name,mic\n06/15/1995,é,1,1,\"\",\u00A0") ]

    kinds = %w[Depository CreditCard Loan Investment Crypto Property Vehicle OtherAsset OtherLiability]
    account = { "type" => "AccountImport", "columns" => ACCOUNT_LABELS, "publish" => true }
    cases << [ "one account of every type", account.merge("csv" => "type,name,amount,currency\n" + kinds.map.with_index { |k, i| "#{k.downcase},#{k},#{i - 4}.00005,#{%w[USD EUR JPY][i % 3]}" }.join("\n"), "choices" => kinds.map { |k| pick.("account_type", k.downcase, value: k) }) ]
    cases << [ "accounts with one name and no name", account.merge("csv" => "type,name,amount\na,Same,1\na,Same,2\na,,-0", "choices" => [ pick.("account_type", "a", value: "Depository") ]) ]

    mint = { "type" => "MintImport", "catalog" => CATALOG, "publish" => true }
    [ "inflows_positive", "inflows_negative" ].each do |sign|
      cases << [ "Mint ties, #{sign}", mint.merge("signage_convention" => sign, "csv" => "Date,Amount,Transaction Type,Account Name\n05/01/2023,1.00005,debit,Checking\n05/01/2023,1.00005,credit,Checking\n05/01/2023,-1.00005,debit,New\n05/01/2023,,debit,New") ]
    end
    cases << [ "Mint with an amount too large to store", mint.merge("csv" => "Date,Amount,Transaction Type,Account Name\n05/01/2023,1,debit,Checking\n05/01/2023,1e15,debit,Checking") ]
    [ "02/28/1994", "03/01/1994" ].each do |date|
      cases << [ "Mint with a date of #{date} on 29 February", mint.merge("today" => "2024-02-29", "csv" => "Date,Amount,Transaction Type,Account Name\n#{date},1,debit,Checking") ]
    end
    cases << [ "Mint with NaN", mint.merge("csv" => "Date,Amount,Transaction Type,Account Name\n05/01/2023,NaN,debit,Checking") ]
    group("publish2", "import", cases)
  end
end
