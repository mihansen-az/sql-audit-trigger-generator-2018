# SQL Server Audit Trigger Generator

> [!NOTE]
> **Written in 2018 and published as a code sample.** It's a single T-SQL script that still runs on current SQL Server versions, and it was tested against SQL Server LocalDB in 2026. For new systems, consider SQL Server's built-in [temporal tables](https://learn.microsoft.com/sql/relational-databases/tables/temporal-tables) or [Change Data Capture](https://learn.microsoft.com/sql/relational-databases/track-changes/about-change-data-capture-sql-server) first. Both arrived after many systems had already adopted the trigger approach.

One T-SQL script that adds **field-level change auditing** to an entire database. It reads the schema and generates an `INSERT` / `UPDATE` / `DELETE` trigger for each table. Each trigger writes one row per changed column to a shared `Audit` table:

| AuditId | TableName | RowId | Operation | PerformedBy | FieldName | OldValue | NewValue |
|---|---|---|---|---|---|---|---|
| 8 | Customer | 1 | U | bob | City | Phoenix | Tempe |
| 9 | Customer | 1 | U | bob | LastUpdatedBy | alice | bob |

There's no per-table code to write or maintain. When the schema changes, re-run the script and the triggers are regenerated to match.

## How it works

- **Generated from metadata:** the script reads `INFORMATION_SCHEMA` (tables, columns, primary keys) and builds each trigger's `CREATE TRIGGER` statement as dynamic SQL.
- **Only changed columns are logged:** each trigger uses `COLUMNS_UPDATED()` and a column-ID bitmask to find the columns an `UPDATE` touched. It then compares old and new values, so a column that was set to its existing value produces no row.
- **Handles multi-row statements:** `INSERTED` and `DELETED` are joined on the primary key with a `FULL OUTER JOIN`, so one statement that changes many rows is audited correctly.
- **Records who made the change:** the user comes from each table's `LastUpdatedBy` column, which the application sets. That gives the real application user, not a shared database login.
- **Safe to re-run:** it only drops and re-creates the `<TableName>Trigger` triggers it generated, and leaves other triggers alone.
- **Reports what it did:** at the end it lists every table as *Audited* or *Skipped*, with the reason.

## Usage

Run it against the target database (requires permission to create tables and triggers):

```
sqlcmd -S <server> -d <database> -i CreateAuditTriggers.sql
```

A table is audited when it:
- is in the `dbo` schema and isn't excluded by name (`Audit`, `ELMAH_Error`, `ListItem`, `ListItemType`, `sysdiagrams`; edit the list near the end of the script),
- has a **single-column primary key** (it's stored in `Audit.RowId`, an `INT`), and
- has a **`LastUpdatedBy`** column.

## Tests

[`tests/Test-AuditTriggers.sql`](tests/Test-AuditTriggers.sql) is an end-to-end test. It creates a throwaway database and runs the generator twice, to prove it can be re-run. It then makes inserts, updates and deletes and checks the resulting audit rows. It also confirms that skipped tables aren't audited and that unrelated triggers survive. Finally it drops the database.

```
sqlcmd -S "(localdb)\MSSQLLocalDB" -b -i tests\Test-AuditTriggers.sql
```

## Changes since 2018

The test above found three bugs in the original script, which are now fixed:

- **User names were cut to 5 characters**, because the trigger declared `@UserName VARCHAR(5)`.
- **Tables with a composite primary key** produced invalid SQL, because of a missing space before `AND`. Those tables are now skipped and reported, since `Audit.RowId` holds a single key.
- **Every trigger in the database was dropped,** including ones the script didn't create. Now it only replaces its own triggers.

Tables without a `LastUpdatedBy` column used to get a trigger that failed at run time. They're now skipped and reported.

## License

[MIT](LICENSE)
