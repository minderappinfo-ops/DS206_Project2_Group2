# Power BI dashboard — `group2_dashboard.pbix` (extra credit)

Power BI Desktop runs on **Windows only**. The member who builds the `.pbix` should:

1. Start the database and run the pipeline once (repository README §3–4):
   ```powershell
   powershell -ExecutionPolicy Bypass -File docker\start.ps1
   python main.py --start_date=1996-07-01 --end_date=1998-05-31
   ```
2. Save the file as `dashboard/group2_dashboard.pbix`.

## 1. Connect to ORDER_DDS

1. Go to **Home → Get data → SQL Server**.
   - Server: `localhost,1433` (or the port in `sql_server_config.cfg`)
   - Database: `ORDER_DDS`
   - Data connectivity mode: **Import**
2. Credentials: choose **Database** and enter the `username` / `password` from `sql_server_config.cfg`.
   - Power BI stores them in *File → Options → Data source settings* on your PC. They are **not saved in the .pbix**.
   - If prompted about encryption, accept the unencrypted / trusted certificate connection to the local container.
3. Select these tables:
   - `dbo.FactOrders`, `dbo.DimDate`
   - `dbo.DimCustomers`, `dbo.DimEmployees`, `dbo.DimProducts`, `dbo.DimCategories`
   - `dbo.DimSuppliers`, `dbo.DimShippers`, `dbo.DimTerritories`, `dbo.DimRegion`

   Optionally also load `dbo.fact_error` and `audit.task_logs` for a data-quality page.

## 2. Model

- **Mark as date table:** select DimDate → *Table tools → Mark as date table* → `full_date`.
- Sort `DimDate[month_name]` by `month_num`. Sort `DimDate[weekday_name]` by `iso_weekday_num`.
- Relationships (Model view, all **many-to-one, single direction**, from FactOrders):

| From (FactOrders) | To | Active |
|---|---|---|
| `order_date_sk` | `DimDate[date_sk]` | ✅ |
| `shipped_date_sk` | `DimDate[date_sk]` | ❌ inactive (used with `USERELATIONSHIP`) |
| `required_date_sk` | `DimDate[date_sk]` | ❌ inactive |
| `Customer_sk` | `DimCustomers[Customer_sk]` | ✅ |
| `Employee_sk` | `DimEmployees[Employee_sk]` | ✅ |
| `Product_sk` | `DimProducts[Product_sk]` | ✅ |
| `Category_sk` | `DimCategories[Category_sk]` | ✅ |
| `Supplier_sk` | `DimSuppliers[Supplier_sk]` | ✅ |
| `Shipper_sk` | `DimShippers[Shipper_sk]` | ✅ |
| `Territory_sk` | `DimTerritories[Territory_sk]` | ✅ |
| `Region_sk` | `DimRegion[Region_sk]` | ✅ |

  Because DimCustomers / DimProducts are SCD2, a fact row is linked to the **version valid on its
  OrderDate** (the pipeline resolves this). Use `IsCurrent = 1` only when you want current attributes.
- **Page filter on every page:** `DimDate[calendar_year]` between 1996 and 1998. The data covers
  1996-07-04 … 1998-05-06, while DimDate runs to 2030.

## 3. Measures

Create them from [`dax_measures.dax`](dax_measures.dax) in a `_Measures` table:

- **12 date-intelligence measures** (requirement ≥ 8): YTD, QTD, MTD, PY, YoY %, PY YTD,
  Prev Month, MoM %, Rolling 3M, Running Total, Orders PY, Net Sales by Ship Date (`USERELATIONSHIP`).
- **9 CALCULATE + FILTER measures** (requirement ≥ 5): Discounted Sales, Late Shipment Sales,
  Late Orders, Late Shipment %, Unshipped Orders, High Value Line Sales, Beverages Sales,
  Discontinued Product Sales, USA Customer Sales.

Format: currency for sales measures; percentage for `%` measures.

## 4. Pages (≥ 2 pages, 3–4 visuals and ≥ 2 slicers on each, Reset button on each)

### Page 1 — Sales Overview

| Visual | Type | Fields |
|---|---|---|
| KPI cards | card | Net Sales, Net Sales YTD, Net Sales YoY %, Orders, Avg Order Value |
| Monthly trend | **line chart (trend)** | X: `DimDate[year_month]`; Y: Net Sales, Net Sales PY |
| Sales by category | **clustered bar (categorical)** | `DimCategories[CategoryName]`, Net Sales; tooltip page = *Product Tooltip* |
| Sales by shipper | **donut (categorical)** | `DimShippers[CompanyName]`, Net Sales |
| Country × year | **matrix (tabular)** | rows `FactOrders[ShipCountry]`, columns `DimDate[calendar_year]`, values Net Sales, Net Sales YoY % |

Slicers: `DimDate[calendar_year]`, `DimCategories[CategoryName]` (and optionally `DimDate[quarter_name]`).

### Page 2 — Customers & Operations

| Visual | Type | Fields |
|---|---|---|
| Top customers | **table (tabular)** | `DimCustomers[CompanyName]`, `DimCustomers[Country]`, Net Sales, Orders, Late Shipment % |
| Sales by employee | bar (categorical) | `DimEmployees[FullName]`, Net Sales, Discounted Sales |
| Sales by region | column (categorical) | `DimRegion[RegionDescription]` → drill down `DimTerritories[TerritoryDescription]` |
| Rolling sales | line / area (trend) | `DimDate[year_month]`, Net Sales Rolling 3M, Net Sales Running Total |

Slicers: `DimRegion[RegionDescription]`, `DimCustomers[Country]`.

### Tooltip page — Product Tooltip

1. Add a new page. In *Format → Page information*, turn **Allow use as tooltip** on. Set the canvas type to **Tooltip**.
2. Add cards: Net Sales, Units Sold, Discounted Sales. Add a bar chart: top 5 `DimProducts[ProductName]` by Net Sales (Top N filter).
3. On the Page 1 category bar chart, go to *Format → Tooltips → Type: Report page → Page: Product Tooltip*.

### Drill-through page — Customer Details

1. Add a new page and drag `DimCustomers[CompanyName]` into **Drill through**. Power BI adds the Back button automatically.
2. Add visuals:
   - cards: Net Sales, Orders, Late Orders
   - a table: `FactOrders[OrderID_dd]`, `FactOrders[OrderDate]`, `DimProducts[ProductName]`, `FactOrders[Quantity]`, Net Sales
   - a line chart of Net Sales by `DimDate[year_month]`
3. To use it: right-click a customer in the Page 2 table → **Drill through → Customer Details**.

### Reset All Slicers button (one per page)

1. Clear every slicer on the page.
2. Open *View → Bookmarks* → **Add**, and rename it "Reset Page 1".
3. In the bookmark's *…* menu, keep **Data** checked and uncheck **Display** / **Current page** if you only want slicers reset.
4. Select *Selected visuals*, then pick the slicers only.
5. *Insert → Buttons → Reset*, then in *Format → Action* set Type = **Bookmark**, Bookmark = "Reset Page 1".
6. Repeat for Page 2. Ctrl+click tests the button in Desktop.

## 5. Checklist against the assignment

- [ ] connected to ORDER_DDS (Import)
- [ ] ≥ 2 pages, 3–4 visuals each, ≥ 2 slicers each
- [ ] ≥ 8 date-intelligence + ≥ 5 CALCULATE/FILTER measures
- [ ] ≥ 2 tabular (matrix + table), ≥ 2 categorical (bar, donut, column), ≥ 1 trend (line)
- [ ] 1 tooltip page + 1 drill-through page
- [ ] Reset All Slicers button on each page
- [ ] saved as `dashboard/group2_dashboard.pbix`
