-- DS 206 Group Project #2 (Group 2)
-- Static DDL: Rerunnable staging raw tables with staging_raw_id_sk IDENTITY primary keys

USE ORDER_DDS;
GO

DROP VIEW IF EXISTS dbo.[Order Details];
DROP TABLE IF EXISTS dbo.OrderDetails;
DROP TABLE IF EXISTS dbo.Orders;
DROP TABLE IF EXISTS dbo.Products;
DROP TABLE IF EXISTS dbo.Territories;
DROP TABLE IF EXISTS dbo.Categories;
DROP TABLE IF EXISTS dbo.Customers;
DROP TABLE IF EXISTS dbo.Employees;
DROP TABLE IF EXISTS dbo.Region;
DROP TABLE IF EXISTS dbo.Shippers;
DROP TABLE IF EXISTS dbo.Suppliers;
GO

CREATE TABLE dbo.Categories(
    staging_raw_id_sk INT IDENTITY(1,1) NOT NULL PRIMARY KEY,
    CategoryID INT NOT NULL,
    CategoryName NVARCHAR(50) NOT NULL,
    Description NVARCHAR(255) NULL,
    loaded_at DATETIME2(0) NOT NULL DEFAULT SYSDATETIME());
GO

CREATE TABLE dbo.Customers(
    staging_raw_id_sk INT IDENTITY(1,1) NOT NULL PRIMARY KEY,
    CustomerID NCHAR(5) NOT NULL,
    CompanyName NVARCHAR(100) NOT NULL,
    ContactName NVARCHAR(100) NULL,
    ContactTitle NVARCHAR(100) NULL,
    Address NVARCHAR(150) NULL,
    City NVARCHAR(50) NULL,
    Region NVARCHAR(50) NULL,
    PostalCode NVARCHAR(25) NULL,
    Country NVARCHAR(50) NULL,
    Phone NVARCHAR(40) NULL,
    Fax NVARCHAR(40) NULL,
    loaded_at DATETIME2(0) NOT NULL DEFAULT SYSDATETIME());
GO

CREATE TABLE dbo.Employees(
    staging_raw_id_sk INT IDENTITY(1,1) NOT NULL PRIMARY KEY,
    EmployeeID INT NOT NULL,
    LastName NVARCHAR(50) NOT NULL,
    FirstName NVARCHAR(50) NOT NULL,
    Title NVARCHAR(100) NULL,
    TitleOfCourtesy NVARCHAR(25) NULL,
    BirthDate DATETIME2(0) NULL,
    HireDate DATETIME2(0) NULL,
    Address NVARCHAR(150) NULL,
    City NVARCHAR(50) NULL,
    Region NVARCHAR(50) NULL,
    PostalCode NVARCHAR(25) NULL,
    Country NVARCHAR(50) NULL,
    HomePhone NVARCHAR(40) NULL,
    Extension NVARCHAR(10) NULL,
    Notes NVARCHAR(1000) NULL,
    ReportsTo INT NULL,
    PhotoPath NVARCHAR(255) NULL,
    loaded_at DATETIME2(0) NOT NULL DEFAULT SYSDATETIME());
GO

CREATE TABLE dbo.Region(
    staging_raw_id_sk INT IDENTITY(1,1) NOT NULL PRIMARY KEY,
    RegionID INT NOT NULL,
    RegionDescription NVARCHAR(50) NOT NULL,
    RegionCategory NVARCHAR(30) NULL,
    RegionImportance NVARCHAR(30) NULL,
    loaded_at DATETIME2(0) NOT NULL DEFAULT SYSDATETIME());
GO

CREATE TABLE dbo.Shippers(
    staging_raw_id_sk INT IDENTITY(1,1) NOT NULL PRIMARY KEY,
    ShipperID INT NOT NULL,
    CompanyName NVARCHAR(100) NOT NULL,
    Phone NVARCHAR(40) NULL,
    loaded_at DATETIME2(0) NOT NULL DEFAULT SYSDATETIME());
GO

CREATE TABLE dbo.Suppliers(
    staging_raw_id_sk INT IDENTITY(1,1) NOT NULL PRIMARY KEY,
    SupplierID INT NOT NULL,
    CompanyName NVARCHAR(100) NOT NULL,
    ContactName NVARCHAR(100) NULL,
    ContactTitle NVARCHAR(100) NULL,
    Address NVARCHAR(150) NULL,
    City NVARCHAR(50) NULL,
    Region NVARCHAR(50) NULL,
    PostalCode NVARCHAR(25) NULL,
    Country NVARCHAR(50) NULL,
    Phone NVARCHAR(40) NULL,
    Fax NVARCHAR(40) NULL,
    HomePage NVARCHAR(255) NULL,
    loaded_at DATETIME2(0) NOT NULL DEFAULT SYSDATETIME());
GO

CREATE TABLE dbo.Territories(
    staging_raw_id_sk INT IDENTITY(1,1) NOT NULL PRIMARY KEY,
    TerritoryID INT NOT NULL,
    TerritoryDescription NVARCHAR(50) NOT NULL,
    TerritoryCode NVARCHAR(10) NULL,
    RegionID INT NOT NULL,
    loaded_at DATETIME2(0) NOT NULL DEFAULT SYSDATETIME());
GO

CREATE TABLE dbo.Products(
    staging_raw_id_sk INT IDENTITY(1,1) NOT NULL PRIMARY KEY,
    ProductID INT NOT NULL,
    ProductName NVARCHAR(100) NOT NULL,
    SupplierID INT NOT NULL,
    CategoryID INT NOT NULL,
    QuantityPerUnit NVARCHAR(50) NULL,
    UnitPrice DECIMAL(10,2) NULL,
    UnitsInStock INT NULL,
    UnitsOnOrder INT NULL,
    ReorderLevel INT NULL,
    Discontinued BIT NOT NULL DEFAULT 0,
    loaded_at DATETIME2(0) NOT NULL DEFAULT SYSDATETIME());
GO

CREATE TABLE dbo.Orders(
    staging_raw_id_sk INT IDENTITY(1,1) NOT NULL PRIMARY KEY,
    OrderID INT NOT NULL,
    CustomerID NCHAR(5) NULL,
    EmployeeID INT NULL,
    OrderDate DATETIME2(0) NULL,
    RequiredDate DATETIME2(0) NULL,
    ShippedDate DATETIME2(0) NULL,
    ShipVia INT NULL,
    Freight DECIMAL(10,2) NULL,
    ShipName NVARCHAR(100) NULL,
    ShipAddress NVARCHAR(150) NULL,
    ShipCity NVARCHAR(50) NULL,
    ShipRegion NVARCHAR(50) NULL,
    ShipPostalCode NVARCHAR(25) NULL,
    ShipCountry NVARCHAR(50) NULL,
    TerritoryID INT NULL,
    loaded_at DATETIME2(0) NOT NULL DEFAULT SYSDATETIME());
GO

CREATE TABLE dbo.OrderDetails(
    staging_raw_id_sk INT IDENTITY(1,1) NOT NULL PRIMARY KEY,
    OrderID INT NOT NULL,
    ProductID INT NOT NULL,
    UnitPrice DECIMAL(10,2) NOT NULL,
    Quantity INT NOT NULL,
    Discount DECIMAL(5,4) NOT NULL DEFAULT 0,
    loaded_at DATETIME2(0) NOT NULL DEFAULT SYSDATETIME());
GO

CREATE OR ALTER VIEW dbo.[Order Details] AS
SELECT * FROM dbo.OrderDetails;
GO
