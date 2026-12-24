# Files counted for the size comparison

Rails files that serve the walking skeleton's features, with `wc -l` on 2026-12-23. See "Run the app" in `../README.md` for what the numbers do and do not say.

```
MODELS
        163 app/models/account.rb
         99 app/models/entry.rb
         34 app/models/transaction.rb
         31 app/models/balance.rb
         23 app/models/valuation.rb
         64 app/models/balance_sheet.rb
         76 app/models/series.rb
         33 app/models/account/chartable.rb
         56 app/models/account/anchorable.rb
         99 app/models/account/opening_balance_manager.rb
         85 app/models/account/activity_feed_data.rb
         37 app/models/account/syncer.rb
         63 app/models/account/sync_complete_event.rb
        140 app/models/balance/base_calculator.rb
         85 app/models/balance/forward_calculator.rb
         46 app/models/balance/sync_cache.rb
         89 app/models/balance/materializer.rb
        151 app/models/balance/chart_series_builder.rb
         61 app/models/balance_sheet/account_group.rb
         63 app/models/balance_sheet/account_totals.rb
         61 app/models/balance_sheet/classification_group.rb
         94 app/models/concerns/accountable.rb
         22 app/models/concerns/monetizable.rb
         29 app/models/depository.rb
         33 app/models/credit_card.rb
         31 app/models/investment.rb
         44 app/models/loan.rb
         57 app/models/property.rb
       1869 total
CONTROLLERS
         73 app/controllers/accounts_controller.rb
        188 app/controllers/transactions_controller.rb
          3 app/controllers/depositories_controller.rb
         12 app/controllers/credit_cards_controller.rb
          3 app/controllers/investments_controller.rb
          7 app/controllers/loans_controller.rb
         99 app/controllers/properties_controller.rb
         87 app/controllers/concerns/accountable_resource.rb
         47 app/controllers/concerns/entryable_resource.rb
         14 app/controllers/concerns/periodable.rb
        533 total
VIEWS
         91 app/views/accounts/_account_sidebar_tabs.html.erb
         65 app/views/accounts/_accountable_group.html.erb
         11 app/views/accounts/_account_type.html.erb
         22 app/views/accounts/_form.html.erb
         12 app/views/accounts/_empty.html.erb
         37 app/views/accounts/new.html.erb
          8 app/views/accounts/show.html.erb
         53 app/views/accounts/new/_container.html.erb
         36 app/views/accounts/new/_method_selector.html.erb
         93 app/views/accounts/show/_activity.html.erb
         44 app/views/accounts/show/_header.html.erb
         27 app/views/accounts/show/_menu.html.erb
         29 app/components/UI/account_page.html.erb
         59 app/components/UI/account_page.rb
         58 app/components/UI/account/chart.html.erb
         72 app/components/UI/account/chart.rb
         94 app/components/UI/account/activity_feed.html.erb
         35 app/components/UI/account/activity_feed.rb
         42 app/components/UI/account/activity_date.html.erb
         31 app/components/UI/account/activity_date.rb
          4 app/views/entries/_entry.html.erb
         27 app/views/entries/_entry_group.html.erb
          4 app/views/entries/_empty.html.erb
         53 app/views/transactions/_form.html.erb
          6 app/views/transactions/new.html.erb
        103 app/views/transactions/_transaction.html.erb
          7 app/views/depositories/_form.html.erb
         14 app/views/depositories/new.html.erb
         38 app/views/credit_cards/_form.html.erb
         14 app/views/credit_cards/new.html.erb
          7 app/views/investments/_form.html.erb
         14 app/views/investments/new.html.erb
         33 app/views/loans/_form.html.erb
         14 app/views/loans/new.html.erb
         27 app/views/properties/new.html.erb
         54 app/views/properties/_form.html.erb
         85 app/views/shared/_money_field.html.erb
         24 app/views/shared/_transaction_type_tabs.html.erb
       1447 total
JS
        570 app/javascript/controllers/time_series_chart_controller.js
         27 app/javascript/controllers/money_field_controller.js
         96 app/javascript/controllers/auto_submit_form_controller.js
        693 total
```
