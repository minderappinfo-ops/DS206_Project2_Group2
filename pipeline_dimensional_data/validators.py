from __future__ import annotations
import json
from datetime import date, datetime
from decimal import Decimal
from typing import Annotated, Any, Iterable, Optional
from pydantic import BaseModel, ConfigDict, Field, StringConstraints, ValidationError, model_validator

MIN_DATE = datetime(1900, 1, 1)

PositiveId = Annotated[int, Field(gt=0)]
Name50 = Annotated[str, StringConstraints(strip_whitespace=True, min_length=1, max_length=50)]
Name100 = Annotated[str, StringConstraints(strip_whitespace=True, min_length=1, max_length=100)]
OptText = Optional[Annotated[str, StringConstraints(max_length=1000)]]
NonNegativeInt = Annotated[int, Field(ge=0)]


def _check_date(value: Optional[datetime], field: str) -> None:
    if value is None:
        return
    if value < MIN_DATE:
        raise ValueError(f"{field} {value:%Y-%m-%d} is before {MIN_DATE:%Y-%m-%d}")
    if value > datetime.now():
        raise ValueError(f"{field} {value:%Y-%m-%d} is in the future")


class StagingModel(BaseModel):
    model_config = ConfigDict(strict=True, extra="ignore", str_strip_whitespace=True)


class CategoryRecord(StagingModel):
    CategoryID: PositiveId
    CategoryName: Name50
    Description: OptText = None


class CustomerRecord(StagingModel):
    CustomerID: Annotated[str, StringConstraints(pattern=r"^[A-Z0-9]{5}$")]
    CompanyName: Name100
    ContactName: OptText = None
    ContactTitle: OptText = None
    Address: OptText = None
    City: OptText = None
    Region: OptText = None
    PostalCode: OptText = None
    Country: OptText = None
    Phone: OptText = None
    Fax: OptText = None


class EmployeeRecord(StagingModel):
    EmployeeID: PositiveId
    LastName: Name50
    FirstName: Name50
    Title: OptText = None
    TitleOfCourtesy: OptText = None
    BirthDate: Optional[datetime] = None
    HireDate: Optional[datetime] = None
    Address: OptText = None
    City: OptText = None
    Region: OptText = None
    PostalCode: OptText = None
    Country: OptText = None
    HomePhone: OptText = None
    Extension: OptText = None
    Notes: OptText = None
    ReportsTo: Optional[PositiveId] = None
    PhotoPath: OptText = None

    @model_validator(mode="after")
    def check_dates(self) -> "EmployeeRecord":
        _check_date(self.BirthDate, "BirthDate")
        _check_date(self.HireDate, "HireDate")
        if self.BirthDate and self.HireDate and self.BirthDate >= self.HireDate:
            raise ValueError("BirthDate must be before HireDate")
        if self.ReportsTo is not None and self.ReportsTo == self.EmployeeID:
            raise ValueError("ReportsTo cannot reference the employee itself")
        return self


class RegionRecord(StagingModel):
    RegionID: PositiveId
    RegionDescription: Name50
    RegionCategory: OptText = None
    RegionImportance: OptText = None


class ShipperRecord(StagingModel):
    ShipperID: PositiveId
    CompanyName: Name100
    Phone: OptText = None


class SupplierRecord(StagingModel):
    SupplierID: PositiveId
    CompanyName: Name100
    ContactName: OptText = None
    ContactTitle: OptText = None
    Address: OptText = None
    City: OptText = None
    Region: OptText = None
    PostalCode: OptText = None
    Country: OptText = None
    Phone: OptText = None
    Fax: OptText = None
    HomePage: OptText = None


class TerritoryRecord(StagingModel):
    TerritoryID: PositiveId
    TerritoryDescription: Name50
    TerritoryCode: OptText = None
    RegionID: PositiveId


class ProductRecord(StagingModel):
    ProductID: PositiveId
    ProductName: Name100
    SupplierID: PositiveId
    CategoryID: PositiveId
    QuantityPerUnit: OptText = None
    UnitPrice: Optional[Annotated[Decimal, Field(gt=0)]] = None
    UnitsInStock: Optional[NonNegativeInt] = None
    UnitsOnOrder: Optional[NonNegativeInt] = None
    ReorderLevel: Optional[NonNegativeInt] = None
    Discontinued: bool


class OrderRecord(StagingModel):
    OrderID: PositiveId
    CustomerID: Optional[str] = None
    EmployeeID: Optional[int] = None
    OrderDate: Optional[datetime] = None
    RequiredDate: Optional[datetime] = None
    ShippedDate: Optional[datetime] = None
    ShipVia: Optional[int] = None
    Freight: Optional[Annotated[Decimal, Field(ge=0)]] = None
    ShipName: OptText = None
    ShipAddress: OptText = None
    ShipCity: OptText = None
    ShipRegion: OptText = None
    ShipPostalCode: OptText = None
    ShipCountry: OptText = None
    TerritoryID: Optional[int] = None

    @model_validator(mode="after")
    def check_dates(self) -> "OrderRecord":
        for field in ("OrderDate", "RequiredDate", "ShippedDate"):
            _check_date(getattr(self, field), field)
        if self.OrderDate and self.RequiredDate and self.RequiredDate < self.OrderDate:
            raise ValueError("RequiredDate is before OrderDate")
        if self.OrderDate and self.ShippedDate and self.ShippedDate < self.OrderDate:
            raise ValueError("ShippedDate is before OrderDate")
        return self


class OrderDetailRecord(StagingModel):
    OrderID: PositiveId
    ProductID: PositiveId
    UnitPrice: Annotated[Decimal, Field(gt=0)]
    Quantity: Annotated[int, Field(gt=0)]
    Discount: Annotated[Decimal, Field(ge=0, le=1)]


#Staging table ----> (model, natural key columns)
STAGING_MODELS: dict[str, tuple[type[StagingModel], tuple[str, ...]]] = {
    "Categories": (CategoryRecord, ("CategoryID",)),
    "Customers": (CustomerRecord, ("CustomerID",)),
    "Employees": (EmployeeRecord, ("EmployeeID",)),
    "Region": (RegionRecord, ("RegionID",)),
    "Shippers": (ShipperRecord, ("ShipperID",)),
    "Suppliers": (SupplierRecord, ("SupplierID",)),
    "Territories": (TerritoryRecord, ("TerritoryID",)),
    "Products": (ProductRecord, ("ProductID",)),
    "Orders": (OrderRecord, ("OrderID",)),
    "OrderDetails": (OrderDetailRecord, ("OrderID", "ProductID")),
}


def _json_default(value: Any) -> str:
    if isinstance(value, (datetime, date)):
        return value.isoformat()
    return str(value)


def natural_key_of(record: dict[str, Any], key_columns: Iterable[str]) -> str:
    return "|".join("NULL" if record.get(col) is None else str(record.get(col)) for col in key_columns)


def validate_record(table: str, record: dict[str, Any]) -> list[dict[str, str]]:
    if table not in STAGING_MODELS:
        raise KeyError(f"No validation model for staging table {table!r}")
    model, _ = STAGING_MODELS[table]
    try:
        model.model_validate(record)
        return []
    except ValidationError as exc:
        errors = []
        for err in exc.errors():
            field = ".".join(str(part) for part in err.get("loc", ())) or "__record__"
            errors.append({"field_name": field, "error_message": err.get("msg", "invalid value")})
        return errors


def validate_records(table: str, records: Iterable[dict[str, Any]]) -> tuple[list[dict], list[dict]]:
    _, key_columns = STAGING_MODELS[table]
    valid, errors = [], []
    for record in records:
        field_errors = validate_record(table, record)
        if not field_errors:
            valid.append(record)
            continue
        raw = json.dumps(record, default=_json_default, ensure_ascii=False)
        for field_error in field_errors:
            errors.append({
                "staging_table": table,
                "staging_raw_id_sk": record.get("staging_raw_id_sk"),
                "natural_key": natural_key_of(record, key_columns),
                "field_name": field_error["field_name"],
                "error_message": field_error["error_message"][:1000],
                "raw_record": raw,
            })
    return valid, errors
