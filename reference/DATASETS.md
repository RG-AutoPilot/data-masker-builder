# Data Masker for SQL Server 7.1 — dataset reference

Two kinds of datasets feed a Substitution / XML / JSON masker rule:

1. **Supplied datasets** — 148 files in `C:\Program Files\Red Gate\Data Masker for SQL Server 7\DataSets\` (`.dmds`). Names below are the underlying identifiers; the GUI DataSet tab shows friendly titles + descriptions and is searchable.
2. **User-defined datasets** — drop a text file in that folder: `.udef` (one value per line) or `.udefc` (correlated, comma-delimited multi-field). Two examples ship: `Country_Names_and_ISO_Codes.udefc`, `Endangered_Mammals.udef`.

The folder is pointed at by `DATASETSDIR=` in the PARFILE.

## Quick picks for common PII

| You want to mask… | Use dataset |
|---|---|
| First name (mixed) | `firstnames_malefemale` (or `male_firstnames` / `female_firstnames`) |
| Last name | `lastnames_l` (long list) or `lastnames_s` (short) |
| Full name in one column | `namesfirstlastmalefemale` (or `nameslastfirstmalefemale`) |
| Email | `random_email_addr` |
| Phone | `random_UK_telephone`, `random_USTelNums`, `random_FR_telephone`, `telno_AU`, `telno_CA` |
| Street address | `random_street_addr`, `full_us_addresses` |
| Town / city | `random_town_names` |
| Postcode/ZIP (correlated w/ town) | `uk_postcode_town_county_correlated`, `us_zip_state_county_correlated` |
| Credit card (valid Luhn) | `numbersLuhnMod10` (text) / `numbersLuhnMod10asnum` (numeric) |
| Card expiry | `creditcardexpriationdates` |
| SSN (USA) | `SSN_Numbers_(USA)` |
| Date of birth / dates | `random_dates` (set range in options) |
| Set column to NULL | `nulls` |
| Leave value unchanged (placeholder) | `donothing` |

**For your current XML/JSON masker rules on `DM_DOCS`:** firstName→`firstnames_malefemale`, lastName→`lastnames_l`, email→`random_email_addr`, phone→`random_UK_telephone`.

## Full catalogue (148 supplied)

**First names:** `male_firstnames`, `female_firstnames`, `firstnames_malefemale` (+ `_DE _ES _FR _NL _PT`, `_shortlist_FR`, `female_firstnames_shortlist_FR`, `male_firstnames_shortlist_FR`)
**Last names:** `lastnames_l`, `lastnames_s`, `lastnames_DE/ES/FR/NL/PT`, `lastnames_shortlist_FR`
**Full/combined names:** `namesfirstlastmale`, `namesfirstlastfemale`, `namesfirstlastmalefemale`, `nameslastfirstmale`, `nameslastfirstfemale`, `nameslastfirstmalefemale`
**Name affixes:** `surname_titles`, `surname_titles_shortlist`, `surname_suffixes`
**Contact / network:** `random_email_addr`, `random_url`, `random_UK_telephone`, `random_USTelNums`, `random_FR_telephone`, `telno_AU`, `telno_CA`, `random_ipaddr`, `maceui48` (MAC)
**Addresses & geography:** `random_street_addr` (+`_FR _IE _NL`), `full_us_addresses`, `random_town_names` (+`_AU _FR _IE _NL`), `postcodes_(Cdn)`, `postcodes_FR`, `postcodes_NL`, `uk_postcode_town_county_correlated`, `us_zip_state_county_correlated`, `au_postcode_town_state_correlated`, `ca_postcode_town_prov_correlated`, `random_US_states`, `random_UK_counties`, `random_IE_counties`, `provinces_(Cdn)`, `states_(AUS)`, `USCountyNames`, `countrys`, `nationalities`
**Financial:** `numbersLuhnMod10`, `numbersLuhnMod10asnum`, `creditcardexpriationdates`, `banknumbers_nl`, `banknumbers_nz`, `random_UK_sortcodes`, `swiftcodes`, and deliberately-invalid cards for negative testing: `invalid_VISA_CCs`, `invalid_MCRD_CCs`, `invalid_AMEX_CCs`, `invalid_DISC_CCs`, `invalid_DINR_CCs`
**Government / national IDs:** `SSN_Numbers_(USA)`, `UK_NI_Numbers`, `SIN_numbers(cdn)`, `nhsnumbers`, `irelandPPSnumbers`, `french_nir_numbers`, `spanish_nif_numbers`, `portugalNIFnumbers`, `BrazilCPFNumbers`, `BrazilCPNJNumbers`, `cprnumbers_dk`, `hkidnumbers_hk`, `nricnumbers_sg`, `said_numbers(sa)`, `medicare_numbers(aus)`, `tfn_numbers(aus)`, `abn_numbers(aus)`, `acn_numbers(aus)`, `ohip_numbers(ontario)`, `burgnumbers_nl`
**Vehicle:** `UK_Vehicle_Reg`, `FR_Vehicle_Reg`
**Dates & datetime:** `random_dates`, `random_dates_str`, `sequential_dates`, `sequential_dates_str`, `fixed_dates`, `fixed_datetimeoffset`, `randomdatetimeoffset`, `months`
**Numbers:** `random_ints`, `random_ints_str`, `random_floats`, `random_floats_str`, `sequential_ints`, `sequential_ints_str`, `fixed_ints`, `formatted_ints`, `random_bits`
**Alphanumeric / strings / text:** `formatted_alnum`, `formatted_alnum_random`, `random_words`, `gibberish_para`, `user_text`, `fileio_text`
**Categorical / misc:** `genders`, `colours`, `occupations`, `departments_FR`, `company_names`, `photos`
**Utility / "additional options" (not PII pools):**
- `donothing` — makes no change (placeholder / disable a column without deleting the rule)
- `nulls` — sets the column to NULL
- `date_fudger`, `number_fudger` — perturb the existing value slightly (variance) rather than replace
- `dateoffsetvariance`, `datevarianceconstant`, `datevariancecorrelated`, `datevariancehashkey`, `dateastextvariancehashkey`, `dateastextvariancerandom`, `sequential_dateoffsets` — shift dates deterministically/correlated (keeps age gaps etc.)

## Dataset options (the "additional options" per rule)

On a rule's **DataSet tab**, each dataset exposes options tuned to it:
- **Unique values only** — enforce distinct replacements (needs a pool large enough for the row count).
- **Uppercase** — force replacements to upper case.
- **Range** — numeric/date datasets let you set start/end bounds (e.g. `random_dates` date range, `random_ints` min/max).
- **Seeding / repeatability** — datasets can be driven so a run is repeatable (same input → same masked output) for referential consistency across runs.
- **Correlated datasets** — one dataset supplies several columns at once so the combination stays valid (e.g. town + county + postcode). Use the `*_correlated` datasets and pick multiple target columns.
- **Format strings** — `formatted_alnum` / `formatted_ints` take a template so output matches a required shape.

## Column-template → dataset mapping (for the CLI `build --mapping-file` path)
The `column-template list` names (e.g. "Given name", "Email address") are higher-level information types; `build` maps each to the right dataset automatically (e.g. Given name → `MFNAME`, Family name → `LNAMEL`). Prefer letting `build` choose rather than hand-coding dataset identifiers.
