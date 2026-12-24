# Rails against Blood

Written by `bin/dx bench`; do not edit. What is measured and how is in [README.md](README.md), every run is in `results.json`.

> **ROUGH. Do not draw conclusions from these numbers.** The machine was busy with other work: its load average was between 192 and 218.6 on 12 cores
> while they were taken. Times are inflated and vary by an unknown amount, and not equally for both sides. Run `bin/dx bench` again on an idle machine.

|  |  |
|---|---|
| Machine | Apple M2 Max, 12 cores, 64 GB, Darwin 27.3.0 arm64 |
| Containers | 12 CPUs, 8214585344 bytes of memory, Docker Desktop, aarch64 |
| Rails | Rails 7.2.2.1, ruby 3.4.13 (2026-11-19 revision 48857d6f2e) +YJIT +PRISM [aarch64-linux], YJIT on, production mode |
| PostgreSQL | 16.16 (Debian 16.16-1.pgdg13+1) |
| Blood | blood 0.0.19 (#54f5e63e, store vintage #c0ae8ad1) |
| Commit | 3251bf72 |
| Taken | calc 2026-12-24 02:59 -0500 |

## Calculators and reports

Median (fastest to slowest; runs). "Rails / Blood" compares the two Linux columns: 10 means Rails took ten times as long. Blood reads its input from memory in every row of this table; Rails does only in `preloaded`. In the other modes Rails also queries PostgreSQL, so the ratio is not one of languages.

| Case | Size | Rails mode | Rails, Linux | Blood, Linux | Rails / Blood | Blood, macOS | Load |
|---|---|---|---|---|---|---|---|
| Balances, forward | 200 | preloaded | 16 ms (16 ms to 16.6 ms; 3) | 12.6 us (12.6 us to 13.2 us; 3) | 1,270 | 47.6 us (9.71 us to 4.08 ms; 3) | 197.6 to 218.6 |
| Balances, forward | 200 | queries | 24.8 ms (23 ms to 34.2 ms; 3) | 12.6 us (12.6 us to 13.2 us; 3) | 1,967 | 47.6 us (9.71 us to 4.08 ms; 3) | 197.6 to 211 |
| Balances, reverse | 200 | preloaded | 18.4 ms (14.2 ms to 34.7 ms; 3) | 11.6 us (10.4 us to 18.3 us; 3) | 1,591 | 17.5 us (17.4 us to 26.5 us; 3) | 197.6 to 208.4 |
| Balances, reverse | 200 | queries | 31.5 ms (21.1 ms to 31.5 ms; 3) | 11.6 us (10.4 us to 18.3 us; 3) | 2,720 | 17.5 us (17.4 us to 26.5 us; 3) | 197.6 to 204.3 |
| Holdings, forward | 200 | preloaded | 20 ms (12.8 ms to 39.7 ms; 3) | 49.2 us (48 us to 60.2 us; 3) | 406 | 71.2 us (55.2 us to 83.2 us; 3) | 192 to 198.7 |
| Holdings, forward | 200 | queries | 14 ms (14 ms to 22.4 ms; 3) | 49.2 us (48 us to 60.2 us; 3) | 285 | 71.2 us (55.2 us to 83.2 us; 3) | 192 to 199.3 |
| Holdings, reverse | 200 | preloaded | 16.6 ms (13.1 ms to 20.9 ms; 3) | 73.1 us (55.5 us to 84.8 us; 3) | 227 | 31.1 us (27.2 us to 742 us; 3) | 192 to 199.3 |
| Holdings, reverse | 200 | queries | 17.9 ms (15.6 ms to 36.9 ms; 3) | 73.1 us (55.5 us to 84.8 us; 3) | 245 | 31.1 us (27.2 us to 742 us; 3) | 192 to 198.6 |

## Answers

4 questions were asked of both sides, and every answer was equal, line for line.
