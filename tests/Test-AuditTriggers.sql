/*
  End-to-end test for CreateAuditTriggers.sql. Run in SQLCMD mode from the repo root:

    sqlcmd -S "(localdb)\MSSQLLocalDB" -b -i tests\Test-AuditTriggers.sql

  It creates a throwaway database, generates the triggers, makes some changes, checks the
  audit rows, and drops the database again. Any failed check stops the run with an error.
*/
:on error exit
SET NOCOUNT ON
GO

IF DB_ID('AuditTriggerTest') IS NOT NULL BEGIN
  ALTER DATABASE AuditTriggerTest SET SINGLE_USER WITH ROLLBACK IMMEDIATE
  DROP DATABASE AuditTriggerTest
END
GO
CREATE DATABASE AuditTriggerTest
GO
USE AuditTriggerTest
GO

-- Audited: single-column key + LastUpdatedBy
CREATE TABLE dbo.Customer (
  CustomerId INT IDENTITY PRIMARY KEY,
  Name VARCHAR(50) NOT NULL,
  City VARCHAR(50) NULL,
  LastUpdatedBy VARCHAR(128) NOT NULL
)

-- Skipped: composite key
CREATE TABLE dbo.OrderLine (
  OrderId INT NOT NULL,
  LineNumber INT NOT NULL,
  Qty INT NOT NULL,
  LastUpdatedBy VARCHAR(128) NOT NULL,
  CONSTRAINT PK_OrderLine PRIMARY KEY (OrderId, LineNumber)
)

-- Skipped: no LastUpdatedBy column
CREATE TABLE dbo.Note (NoteId INT IDENTITY PRIMARY KEY, Body VARCHAR(100) NOT NULL)
GO

-- A trigger the generator did not create; it must survive
CREATE TRIGGER dbo.NoteGuard ON dbo.Note FOR INSERT AS SET NOCOUNT ON
GO

:r CreateAuditTriggers.sql
GO

-- Run twice to prove the script can be re-run safely
:r CreateAuditTriggers.sql
GO

INSERT dbo.Customer (Name, City, LastUpdatedBy) VALUES ('Acme', 'Phoenix', 'alice')
UPDATE dbo.Customer SET City = 'Tempe', LastUpdatedBy = 'a_rather_long_user_name' WHERE Name = 'Acme'
DELETE dbo.Customer WHERE Name = 'Acme'
INSERT dbo.OrderLine (OrderId, LineNumber, Qty, LastUpdatedBy) VALUES (1, 1, 5, 'dave')
UPDATE dbo.OrderLine SET Qty = 7 WHERE OrderId = 1
INSERT dbo.Note (Body) VALUES ('hello')
GO

DECLARE @failures TABLE (Message VARCHAR(200))

IF (SELECT COUNT(*) FROM dbo.Audit WHERE TableName = 'Customer' AND Operation = 'I') <> 4
  INSERT @failures VALUES ('Insert should log 4 columns')

IF NOT EXISTS (SELECT * FROM dbo.Audit WHERE Operation = 'U' AND FieldName = 'City' AND OldValue = 'Phoenix' AND NewValue = 'Tempe')
  INSERT @failures VALUES ('Update should log City Phoenix -> Tempe')

IF EXISTS (SELECT * FROM dbo.Audit WHERE Operation = 'U' AND FieldName = 'Name')
  INSERT @failures VALUES ('Update should not log unchanged columns')

IF NOT EXISTS (SELECT * FROM dbo.Audit WHERE PerformedBy = 'a_rather_long_user_name')
  INSERT @failures VALUES ('PerformedBy should not be truncated')

IF (SELECT COUNT(*) FROM dbo.Audit WHERE TableName = 'Customer' AND Operation = 'D') <> 4
  INSERT @failures VALUES ('Delete should log 4 columns')

IF EXISTS (SELECT * FROM dbo.Audit WHERE TableName IN ('OrderLine', 'Note'))
  INSERT @failures VALUES ('Skipped tables should not be audited')

IF OBJECT_ID('dbo.NoteGuard', 'TR') IS NULL
  INSERT @failures VALUES ('Unrelated triggers must not be dropped')

IF EXISTS (SELECT * FROM @failures) BEGIN
  SELECT Message AS Failure FROM @failures
  RAISERROR('Audit trigger tests FAILED', 16, 1)
END
ELSE
  PRINT 'All audit trigger tests passed.'
GO

USE master
GO
ALTER DATABASE AuditTriggerTest SET SINGLE_USER WITH ROLLBACK IMMEDIATE
DROP DATABASE AuditTriggerTest
GO
