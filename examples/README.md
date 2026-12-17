# Example inputs (synthetic - no real data)

These are made-up sheets so you can try the skill without a database or any customer data.

| File | Archetype | Demonstrates |
|---|---|---|
| `sample-columnlist.csv` | A - column list only | Everything inferred from the column name; `OrderStatus` filtered as noise, `CustomerName` vs `Customer.*` consistency hint. |
| `sample-audit-sheet.csv` | C - audit sheet | `Masking` Yes/No/blank honoured; data types present; free-text and a "do not mask" code column. |
| `sample-tdm-plan.csv` | B - TDM masking plan | `TRANSFORMER` translated to templates; `APPROVED=N` kept as excluded. |

Try:
```powershell
..\scripts\New-MaskingProposal.ps1 -FromCsv .\sample-audit-sheet.csv -OutDir .\out
```
Open `out\masking-proposal.html`.
