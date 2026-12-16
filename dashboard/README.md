# Power BI dashboard: Northwind sales (extra credit, Group 2)
 
| Page | Purpose |
|---|---|
| **Sales Overview** | Revenue, growth and where orders ship |
| **Customers & Operations** | Who buys, who sells, and how reliably orders ship on time |
| **Category Tooltip** *(tooltip, hidden)* | Pops up when you hover over a bar in **Sales by category** |
| **Customer Details** *(drill-through, hidden)* | Profile of one customer: right-click a customer → **Drill through** |
 
The report is `group2_dashboard.pbix`; every measure is also listed in `dax_measures.dax`.
 
---
 
## 1. Refresh the report (Windows)
 
1. **Start the database and load it** (repository root):
   ```powershell
   powershell -ExecutionPolicy Bypass -File docker\start.ps1
   python main.py --start_date=1996-07-01 --end_date=1998-05-31
   ```
2. **Open** `dashboard/group2_dashboard.pbix` in Power BI Desktop.
3. **Refresh:** go to *Home → Refresh*. When asked for credentials:
   - choose **Database**,
   - enter `sa` and the password from `sql_server_config.cfg`,
   - if it asks about encryption, click **OK** / **Connect** for the local container.
 
   Is your SQL Server on another server name or port? Go to *Home → Transform data → Edit parameters* and set
   `SqlServer` (for example `localhost` or `localhost,14333`), then refresh.
4. **Check** the numbers against §7 below.
 
### Data refresh and connectivity
 
The report is built in Import mode: the query results are stored in `group2_dashboard.pbix`, so the
dashboard can be viewed without a database connection. A connection to `ORDER_DDS` is required only to
refresh the data. Credentials are stored in the local Power BI data-source settings of each machine and
are not part of the file.
 
| Environment | `SqlServer` parameter | Authentication | Refresh |
|---|---|---|---|
| Local SQL Server, default instance, `ORDER_DDS` loaded | `localhost` | Windows, or SQL login `sa` | Supported |
| Docker setup of this repository (`docker\start.ps1`, `main.py`) | `localhost` or `localhost,1433` | SQL login `sa` (password in `sql_server_config.cfg`) | Supported |
| SQL Server on a non-default port or a named instance | e.g. `localhost,14333`, `localhost\SQLEXPRESS` | As configured on that server | Supported after updating the parameter |
 
---
 
## 2. Data model
 
The report imports ten tables from `ORDER_DDS` through `Sql.Database(SqlServer, SqlDatabase)`. The server and
database names are report parameters (`SqlServer` = `localhost`, `SqlDatabase` = `ORDER_DDS`).
 
| Table | Role |
|---|---|
| `FactOrders` | Fact table, one row per order line (2,155 rows) |
| `DimDate` | Date dimension, marked as the date table on `full_date`; limited to 1996–1998 in Power Query |
| `DimCustomers`, `DimProducts` | SCD2 dimensions; each fact row is linked to the version valid on its order date |
| `DimEmployees`, `DimCategories`, `DimShippers` | SCD1 dimensions |
| `DimSuppliers` | SCD3 dimension (current and prior contact) |
| `DimRegion`, `DimTerritories` | SCD4 dimensions (current tables) |
| `KeyMeasures` | Measure table holding all 45 DAX measures |
 
All relationships are many-to-one and single-direction from `FactOrders` to the dimensions.
`order_date_sk → DimDate` is active; `shipped_date_sk` and `required_date_sk → DimDate` are inactive and are
used through `USERELATIONSHIP`.
 
---
 
## 3. Measures
 
45 measures, grouped in display folders of `KeyMeasures`:
 
| Folder | Count | Measures |
|---|---|---|
| 1 · Core | 12 | Net Sales, Gross Sales, Discount Given, Avg Discount %, Units Sold, Orders, Customers, Avg Order Value, Avg Days to Ship, Late Shipment %, Net Sales Share %, Last Order Date |
| 2 · Date intelligence | 13 | Net Sales YTD, QTD, MTD, PY, YoY %, PM, MoM %, Rolling 3M, Orders PY, Net Sales by Ship Date (`USERELATIONSHIP`), Net Sales YTD (latest), Net Sales PY YTD (latest), YTD Growth % |
| 3 · CALCULATE + FILTER | 7 | Discounted Sales, Late Orders, Unshipped Orders, Big Ticket Sales, Discontinued Product Sales, Loyal Customer Sales, Cumulative Net Sales |
| 4 · UI | 13 | Selected Years, chart titles, Selected Customer, Selected Category, YTD Growth Label, conditional colours |
 
Notes on definitions:
- *Late Shipment %* is the share of **shipped** orders delivered after the required date.
- *YTD Growth %* compares 1 January up to the last order date with the same days of the previous year. It is
  blank when the previous year is not fully covered by data (e.g. 1997 vs. 1996, which starts in July).
- *Net Sales PY* and *Cumulative Net Sales* stop at the last order date (6 May 1998).
 
---
 
## 4. Pages and visuals
 
### Sales Overview
- **Slicers:** Year (synced with page 2), Category, Ship country; *Reset all slicers* button; page navigator.
- **KPI cards:** Net sales, YTD growth vs. last year, Orders, Average order value.
- **Sales by category** (clustered bar, categorical): report-page tooltip *Category Tooltip*.
- **Monthly sales vs. last year** (line, trend): net sales and the same month of the previous year.
- **Shipper share** (donut, categorical): share of net sales by shipper.
- **Net sales by ship country and year** (matrix, tabular): heat map, sorted by total.
 
### Customers & Operations
- **Slicers:** Year, Sales region, Customer country; *Reset all slicers* button; page navigator.
- **KPI cards:** Active customers, Orders shipped late, Average days to ship, Orders not shipped yet.
- **Sales by employee** (clustered bar, categorical).
- **Orders and late-shipment rate by month** (column + line combo, trend).
- **Sales by region** (column, categorical): drill-down from region to territory.
- **Customer leaderboard** (table, tabular): company, country, orders, net sales, late %; source of the drill-through.
 
### Category Tooltip
Category name, net sales, units, average discount and monthly net sales for the hovered category.
 
### Customer Details (drill-through on `DimCustomers[CompanyName]`)
Customer name, net sales, orders and late %; *Purchases over time* (net sales per month);
*Net sales by category*; *Order lines* table (newest first); Back button.
 
---
 
## 5. Design
 
Design choices follow Lecture 13:
- **Layout:** filters sit in the upper-left rail, and each page has 4 related charts.
- **Charts:** a horizontal sorted bar for comparison, a line for trend, a donut only for 3 slices, and a heat-map matrix for contribution.
- **Colour:** bar charts use one blue scale where darker = higher net sales; lines are blue, last year is grey;
  green / amber / red follow convention for YTD growth and late %.
- **Dynamic titles:** chart titles show the selected years.
- **Chart anatomy:** every chart has a title, a subtitle that explains the encoding, axis titles with units
  where an axis is shown, data labels where the axis is hidden, and a legend when there is more than one series.
- **Clean look:** the visual header is hidden on KPI cards; containers use small 4 px corners.
 
---
 
## 6. Using it
 
- **Ctrl + click** a button while you're in Power BI Desktop (a plain click works in the Service).
- **Drill through:** right-click a company in **Customer leaderboard** → *Drill through* → *Customer Details*.
- **Tooltip:** hover over a bar in **Sales by category**.
- **Drill down:** on **Sales by region**, click the down-arrow in the visual header, then click a region.
 
---
 
## 7. Expected values after refresh (no slicers selected)
 
Calculated independently from `data/raw_data_source.xlsx`:
 
| KPI | Value |
|---|---|
| Net sales | **$1,265,793** (1996: $208,084 · 1997: $617,085 · 1998: $440,624) |
| Orders | **830** |
| Average order value | **$1,525** |
| YTD growth (1 Jan – 6 May 1998 vs. the same days of 1997) | **+119.4 %** |
| Active customers | **89** |
| Orders shipped late | **4.6 %** (37 of 809 shipped orders) |
| Average days to ship | **8.5** |
| Orders not shipped yet | **21** |
| Top category / employee / shipper | Beverages $267,868 · Margaret Peacock $232,891 · United Package $533,548 |
 
---
 
## 8. Files
 
```
dashboard/
├── group2_dashboard.pbix         ← the report (open in Power BI Desktop)
├── dax_measures.dax              ← all measures in one readable file
└── README.md
```
