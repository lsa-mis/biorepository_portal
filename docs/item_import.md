# Importing items from CSV

This document explains how a collection's specimens are loaded into the portal from CSV exports. It covers the `items`, `preparations` and `identifications` tables: what the files must look like, what each step writes or deletes, how errors are reported, and what to watch out for.

The entry point is `CollectionsController#import` ([`app/controllers/collections_controller.rb`](../app/controllers/collections_controller.rb)). Code references are relative to the repository root.

## Contents

1. [Overview](#1-overview)
2. [Who can import, and where](#2-who-can-import-and-where)
3. [The controller action](#3-the-controller-action)
4. [Column mapping (`map_fields`)](#4-column-mapping-map_fields)
5. [Occurrence file → items and preparations](#5-occurrence-file--items-and-preparations)
6. [Identification file → identifications](#6-identification-file--identifications)
7. [Errors, logs and the import report](#7-errors-logs-and-the-import-report)
8. [Effects on other data](#8-effects-on-other-data)
9. [Checklist for preparing files](#9-checklist-for-preparing-files)
10. [Known gaps](#10-known-gaps)
11. [Code map](#11-code-map)

---

## 1. Overview

An import takes one or two CSV files for **one collection**:

| File | File name must contain | Service | Writes to |
|---|---|---|---|
| Occurrence file | `occurrence` | [`ItemImportService`](../app/services/item_import_service.rb) | `items`, `preparations` (and deletes items) |
| Identification file | `identification` | [`IdentificationImportService`](../app/services/identification_import_service.rb) | `identifications` |

```
upload (1–2 CSV files)
        │
        ▼
CollectionsController#import ── checks: super admin, files present, .csv, names
        │
        ├─► ItemImportService            (occurrence file, always first)
        │     ├─ create/update items
        │     ├─ sync each item's preparations in place
        │     └─ delete the collection's items that are not in the file
        │
        ├─► IdentificationImportService  (identification file)
        │     └─ replace identifications of each item listed in the file
        │
        ├─► one ItemImportLog row per file
        └─► redirect back with a success or error flash
```

The occurrence file is a **full snapshot** of the collection. Any item of the collection that is not in it is deleted. The identification file, by contrast, only changes the items it lists.

The import runs **synchronously inside the web request**. There is no background job. A large file keeps the request (and the browser tab) busy until it finishes.

---

## 2. Who can import, and where

- **Permission:** super admins only (`CollectionPolicy#import?` → `is_super_admin?`). Collection admins can't import, and the form is hidden from them.
- **Form:** on the collection page, rendered from [`collections/_import.html.erb`](../app/views/collections/_import.html.erb). It is a multi-file picker (`files[]`, `.csv` only) plus a hidden `collection_id`.
- **Route:** `POST /collections/import` (`import_collections_path`).
- On submit, the page shows a spinner and the message "Import initiated. Please wait without refreshing the page." The form posts without Turbo (`data-turbo=false`), so the browser waits for the full response.

---

## 3. The controller action

`CollectionsController#import`, step by step:

1. `authorize Collection, :import?` checks that the user is a super admin.
2. Loads the collection from `params[:collection_id]`.
3. Validates the upload and stops with a message if:
   - no file was chosen ("No file added"),
   - any file is not `text/csv` or doesn't end in `.csv` ("Only CSV files allowed"),
   - no file name contains `occurrence` or `identification`, compared case-insensitively (*File names must include "occurrence" or "identification"*).
4. Picks the **first** file whose name contains `occurrence` and the **first** whose name contains `identification`. Other files are ignored.
5. Runs the **occurrence import first**, then the identification import, so identifications can attach to items created in the same upload. The order of files in the picker doesn't matter.
6. After each service, writes an `ItemImportLog` row (see [section 7](#7-errors-logs-and-the-import-report)) and adds up the error counts.
7. Redirects back with a flash that stays on screen until dismissed:
   - "Import finished successfully.", or
   - "Import finished with *N* error(s). Please check reports for details"

Either file can be uploaded alone.

---

## 4. Column mapping (`map_fields`)

Neither service hard-codes column names. Both read the CSV **header row** and look each header up in the `map_fields` table:

| Column | Meaning |
|---|---|
| `table` | `items`, `preparations` or `identifications` (`collections` rows exist but aren't used by the import) |
| `specify_field` | The CSV header exactly as exported from Specify, e.g. `catalogNumber` |
| `rails_field` | The database column it fills, e.g. `catalog_number` |
| `caption` | A display label used elsewhere in the app |

Rules:

- A header is matched **exactly** (after trimming spaces) and is case-sensitive.
- Headers that aren't in `map_fields` are **ignored**. Their position doesn't shift other columns, because values are read by column index (occurrence file) or header name (identification file).
- A mapping whose `rails_field` contains `ignore` (e.g. `year_ignore`, `filter_ignore`, `occurrence_id_ignore`) is skipped on purpose.
- Mappings are created by [`db/seeds.rb`](../db/seeds.rb). There is no admin screen for them. A new or renamed Specify column needs a new `map_fields` row (and a database column) before it is imported.

Current mappings:

<details>
<summary>Occurrence file: <code>items</code> and <code>preparations</code></summary>

| CSV header | Column | Type handling |
|---|---|---|
| `occurrenceID` | `items.occurrence_id` | Required; also the key (see below) |
| `catalogNumber` | `catalog_number` | text |
| `modified` | `modified` | date (`Date.parse`; invalid → empty) |
| `recordedBy` | `recorded_by` | text |
| `individualCount` | `individual_count` | integer |
| `sex` | `sex` | text |
| `lifeStage` | `life_stage` | text |
| `reproductiveCondition` | `reproductive_condition` | text |
| `vitality` | `vitality` | text |
| `otherCatalogNumbers` | `other_catalog_numbers` | text |
| `occurrenceRemarks` | `occurrence_remarks` | text |
| `organismRemarks` | `organism_remarks` | text |
| `associatedSequences` | `associated_sequences` | text |
| `fieldNumber` | `field_number` | text |
| `eventDate` | `event_date_start`, `event_date_end` | date or date range (see below) |
| `verbatimEventDate` | `verbatim_event_date` | text |
| `samplingProtocol` | `sampling_protocol` | text |
| `eventRemarks` | `event_remarks` | text |
| `continent`, `country`, `stateProvince`, `county`, `locality`, `verbatimLocality` | matching columns | text |
| `verbatimElevation` | `verbatim_elevation` | text |
| `minimumElevationInMeters`, `maximumElevationInMeters` | matching columns | decimal |
| `decimalLatitude`, `decimalLongitude` | matching columns | decimal |
| `coordinateUncertaintyInMeters` | `coordinate_uncertainty_in_meters` | decimal |
| `verbatimCoordinates` | `verbatim_coordinates` | text |
| `georeferencedBy` | `georeferenced_by` | text |
| `georeferencedDate` | `georeferenced_date` | date (`Date.parse`) |
| `geodeticDatum`, `georeferenceProtocol` | matching columns | text |
| `preparations` | rows in `preparations` | see [Preparations](#preparations) |
| `year`, `month`, `day`, `Sensitive Filter - DO NOT MAP` | — | ignored |

</details>

<details>
<summary>Identification file: <code>identifications</code></summary>

| CSV header | Column | Type handling |
|---|---|---|
| `occurrenceID` | — | Must be the **first column**; used to find the item, not stored |
| `catalogNumber` | — | ignored |
| `isCurrent` | `current` | `true`/`1`/`yes` → true, `false`/`0`/`no` → false, anything else → left at the default (false) |
| `typeStatus`, `identifiedBy`, `identificationRemarks` | matching columns | text |
| `dateIdentified` | `date_identified` | stored as text, not parsed |
| `scientificName`, `scientificNameAuthorship` | matching columns | text |
| `kingdom`, `phylum`, `family`, `genus`, `specificEpithet`, `infraspecificEpithet`, `taxonRank` | matching columns | text |
| `class` | `class_name` | text |
| `order` | `order_name` | text |
| `vernacularName` | `vernacular_name` | text |

</details>

---

## 5. Occurrence file → items and preparations

[`ItemImportService#call`](../app/services/item_import_service.rb)

### Before reading rows

- Loads **all** existing items of the collection into memory, keyed by `occurrence_id`.
- Remembers all those occurrence ids as "not seen yet".

### For each row

The file is read with headers, and a UTF-8 byte order mark (as Excel writes it) is handled.

1. **Clean values.** All double quotes (`"`) are removed from every value, and the value is trimmed.
2. **Find the key.** The **first column** is the occurrence id, whatever its header says. Rows with an empty first column are skipped.
3. **Mark as seen.** The id is removed from the "not seen" set *before* saving, so an item whose update fails is not deleted at the end.
4. **Find or build the item.** Uses the existing item with that occurrence id, or a new `Item` in this collection.
5. **Assign fields.** Each mapped column is assigned using the type rules in the table above. An **empty cell clears the field** (sets it to `NULL`). Columns missing from the file leave the field as it is.
6. **No preparations → no item.** If the `preparations` cell is empty, an existing item is **deleted** (`item.destroy`) and a new one is not created. Items without preparations are not kept in the portal.
7. **Save the item.** Validations: `collection_id` is present, and `occurrence_id` is present and unique within the collection. If saving fails, an error is recorded and the row's preparations are not touched.
8. **Sync preparations.** The preparations in the cell are compared with the item's existing preparations and updated in place: matched ones are updated, new ones created, and ones no longer listed deleted (see below).

If the same occurrence id appears on two rows, the later row updates the item the earlier row created.

### Preparations

The `preparations` cell lists one or more preparations, separated by `;`. Each preparation has up to three parts separated by `:`.

```
<prep type> - <count> : <barcode> : <description> ; <next preparation> ...
```

Example: `Whole - 1: BC1: in ethanol; Tissue - 2: BC2`

| Part | Rule |
|---|---|
| Prep type | Text before the first `-` in the first part, trimmed. A preparation with no type is skipped. |
| Count | Text after the first `-`, as an integer. Missing → **0**, which shows as "Temporarily unavailable" in the portal. |
| Barcode | Second `:` part, trimmed (optional) |
| Description | Third `:` part, trimmed (optional). On screen, only the text before the first `\|` is shown. |

#### How file entries are matched to existing preparations

The file has no preparation ids, so `ItemImportService#match_preparations` pairs each entry with at most one existing preparation of the item. It runs three passes, from strictest to loosest, so an entry claims its exact counterpart before a looser rule can take it:

| Pass | Matches when | Typical case |
|---|---|---|
| 1 | Same prep type, barcode and description | Unchanged (the count may differ) |
| 2 | Same prep type and the same barcode, which is present | Description edited |
| 3 | Same prep type, and at least one side has no barcode | Barcode added or removed, or neither has one. Ties go in file order against database order. |

Then, in one transaction per item:

- **Matched** preparations get the file's count, barcode and description. They **keep their id**. If nothing changed, nothing is written.
- **Unmatched entries** are created as new preparations.
- **Existing preparations that nothing matched** are deleted.
- If any preparation fails to save, the whole transaction is rolled back and the item keeps the preparations it had before. The failure is reported as an error.

**Two different barcodes always mean two different preparations.** If a preparation's barcode changes from `BC1` to `BC2`, the old preparation is deleted and a new one is created. Prep types are compared exactly, so changing the type (including its spelling or capitalization) also counts as a new preparation.

Cart rows point to preparations by id, so they are unaffected by imports that don't remove the preparation. [Section 8](#8-effects-on-other-data) has the details.

### Dates

- `modified` and `georeferencedDate` are parsed with Ruby's `Date.parse`. A value it can't read is stored as empty, without an error.
- `eventDate` is parsed more carefully (`handle_event_date`):
  - **A single date** sets `event_date_start` and clears `event_date_end`. Accepted formats, tried in this order: `2024-09-16`, `09/16/2024`, `09-16-2024`, `2024-09`, `2024`, `9/16/24`, `9-16-24`, `16/9/24`, `16-9-24`, and written-out dates such as `16 September 2024`. A time part (`2024-09-16T10:30`, `2024-09-16 10:30+02:00`) is dropped.
  - **A range** `start/end` (ISO 8601, e.g. `2024-09-16/2024-09-20`) sets both dates. A value is first tried as a single date, so `9/16/24` is read as one date, not as a range.
  - **Two-digit years** that would fall in the future are moved back 100 years (`5/1/70` → 1970).
  - **Empty** clears both dates.
  - **Unreadable** values are recorded as an error ("Invalid eventDate format"). The rest of the row is still saved.

### After all rows

`cleanup_removed_items` deletes every item of the collection whose occurrence id never appeared in the file. Their identifications and preparations are deleted with them.

If the file can't be read at all (for example, malformed CSV), the service stops, reports one error, and **skips this cleanup**. Rows processed before the failure keep their changes.

---

## 6. Identification file → identifications

[`IdentificationImportService#call`](../app/services/identification_import_service.rb)

1. **Group rows by item.** The **first column** is the occurrence id. Rows with an empty first column are skipped. All rows with the same id form one group, one row per identification (an item can have several).
2. **Find the items.** Only items of **this collection** are looked up. Occurrence ids that aren't found are written to the log file (the count and the first 20 ids) and skipped. They are **not** counted as errors and don't appear in the import report.
3. **Replace identifications per item,** in one transaction per item:
   - Delete the item's existing identifications.
   - Build one identification per row, using the header names to find the mapped columns. Empty cells are skipped and keep the column default.
   - Save them. If **any** fails, the transaction is rolled back and the item keeps its old identifications. Each failure is recorded as an error.

Items that aren't in the identification file keep their identifications unchanged.

### The current identification

An item's display name (on item pages, in the cart, in loan and information requests) uses its **current** identification (`Item#current_identification`, where `current = true`). Searches look through all of an item's identifications. Mark exactly one row per item with `isCurrent = true`:

- With **none**, the item is shown by its catalog number only, with no scientific or common name.
- With **more than one**, which one is used is undefined.

---

## 7. Errors, logs and the import report

Every problem is recorded in three places:

| Where | What | Who sees it |
|---|---|---|
| Flash message after the import | Total error count | The importing user |
| `item_import_logs` table, one row per file | Date, user (name and email), collection, status (`completed` or `completed with errors`), and notes. Notes list each error, or "… completed successfully. Total time: N minutes." | Admins, through **Reports → Import Data Report** (filter by date range and collection) |
| `log/import_collections_data.log` on the server | Start and end of each file, each error, and occurrence ids not found by the identification import | Developers |

Each error note names the occurrence id and the reason, for example:

```
Occurrence import: Failed to save item. Item: occ-17. Error: Occurrence has already been taken
Occurrence import: Invalid eventDate format. Item: occ-23. Error: '31/31/2024'
Identification import: Failed to save identification. Item: occ-40. Error: ...
```

An error on one row doesn't stop the import. The remaining rows are still processed.

---

## 8. Effects on other data

Deleting or changing rows affects carts and requests:

| Import action | Effect |
|---|---|
| Preparation matched and updated in place | Carts keep it. A lower count is applied to cart rows on the user's next checkout visit. |
| Preparation deleted (no longer listed, or its barcode or prep type changed) | Cart rows pointing to it get `preparation_id = NULL` (foreign key `on_delete: :nullify`). They disappear from the cart, and on the user's next checkout visit they move to **Temporarily Unavailable**. See [Checkout §5](checkout.md#5-unavailable-and-no-longer-available-items). |
| Preparation count set to 0 | The item page shows the preparation as unavailable, and cart rows move to Temporarily Unavailable on the next checkout visit. |
| Item deleted (not in the file, or no preparations) | Its preparations and identifications are deleted. Cart rows get `item_id = NULL` and later show under **No Longer Available**. `unavailables` rows for the item are deleted (foreign key cascade). |
| Any | Loan and information requests already sent are **not** affected. They store a text copy of the items. |

The home page's item count (`number_of_items_to_loan`) is cached for 10 hours and is not refreshed by an import.

---

## 9. Checklist for preparing files

- [ ] The file names contain `occurrence` and `identification` (for example `mpabi_occurrence.csv`). A name should not contain both words.
- [ ] Both files are saved as CSV with a `.csv` extension. UTF-8 with or without a byte order mark is fine.
- [ ] The first column of **both** files is `occurrenceID`.
- [ ] The headers are the exact Specify names listed in [section 4](#4-column-mapping-map_fields). Any other columns are ignored.
- [ ] The occurrence file contains **every** item of the collection. Items left out are deleted.
- [ ] Every item has at least one preparation, in the form `Type - count: barcode: description`. Items without one are deleted or not created.
- [ ] Prep types contain no `-`, and descriptions contain no `:` (see [Known gaps](#10-known-gaps)).
- [ ] Each item has exactly one identification with `isCurrent = true`.
- [ ] Values don't rely on double quotes. They are removed from the occurrence file.
- [ ] Upload both files in the **same** import when identifications reference new items.

---

## 10. Known gaps

| # | Gap | Effect |
|---|---|---|
| 1 | A prep type is cut at its first `-`, and the count is whatever follows it. | `Skin-Skeleton - 1` becomes type `Skin` with count 0. |
| 2 | Only the first three `:` parts of a preparation are read. | A description containing `:` is cut off. |
| 3 | All `"` characters are removed from occurrence values. | Text such as `12" long` loses the quote mark. |
| 4 | Saving an item and syncing its preparations are separate steps. | If the preparations fail to save, the item's own field changes are kept. Its preparations stay as they were before the import. |
| 5 | The occurrence file is a full snapshot with no safeguard. | Uploading a partial or wrong file (for example, another collection's export) deletes most of the collection's items. A confirmation step, or a limit on how many items an import may delete, would protect against this. |
| 6 | The import runs inside the web request. | Large files can take minutes. A proxy or server timeout can cut the request off while the import keeps running or stops part-way. Moving it to a background job would avoid this. |
| 7 | `modified` and `georeferencedDate` use `Date.parse` without error reporting, unlike `eventDate`. | Bad values silently become empty. |
| 8 | Occurrence ids in the identification file that don't exist in the collection are only written to the server log. | They don't appear in the import report. |
| 9 | File names are matched with a plain substring check. | A file named, for example, `occurrence_identification.csv` is used for both imports. |
| 10 | `map_fields` can only be changed through seeds or the console. | Adding a column needs a developer. |

---

## 11. Code map

| Concern | File |
|---|---|
| Upload checks, order of imports, log rows, flash | [`app/controllers/collections_controller.rb`](../app/controllers/collections_controller.rb) (`import`, `run_import`, `create_import_log_record`) |
| Occurrence import | [`app/services/item_import_service.rb`](../app/services/item_import_service.rb) |
| Identification import | [`app/services/identification_import_service.rb`](../app/services/identification_import_service.rb) |
| Server log file | [`app/services/import_log.rb`](../app/services/import_log.rb) → `log/import_collections_data.log` |
| Import report | `ReportsController#import_data_report` ([`app/controllers/reports_controller.rb`](../app/controllers/reports_controller.rb)), model [`item_import_log.rb`](../app/models/item_import_log.rb) |
| Column mappings | `map_fields` table, seeded in [`db/seeds.rb`](../db/seeds.rb) |
| Permission | `CollectionPolicy#import?` in [`app/policies/collection_policy.rb`](../app/policies/collection_policy.rb) |
| Upload form | [`app/views/collections/_import.html.erb`](../app/views/collections/_import.html.erb) |
| Models | [`item.rb`](../app/models/item.rb), [`preparation.rb`](../app/models/preparation.rb), [`identification.rb`](../app/models/identification.rb) |
| Tests | [`spec/services/item_import_service_spec.rb`](../spec/services/item_import_service_spec.rb), [`spec/services/identification_import_service_spec.rb`](../spec/services/identification_import_service_spec.rb), [`spec/requests/collections_import_action_spec.rb`](../spec/requests/collections_import_action_spec.rb) |
