from __future__ import annotations
from datetime import datetime, timedelta
from decimal import Decimal
import pytest
from pipeline_dimensional_data import validators as v


def test_every_staging_table_has_a_model():
    assert set(v.STAGING_MODELS) == {"Categories",
                                     "Customers",
                                     "Employees",
                                     "Region",
                                     "Shippers",
                                     "Suppliers",
                                     "Territories",
                                     "Products",
                                     "Orders",
                                     "OrderDetails"}


# ---------------------- Valid Records ----------------------
def test_valid_order_detail(valid_order_detail):
    assert v.validate_record("OrderDetails", valid_order_detail) == []


def test_valid_order(valid_order):
    assert v.validate_record("Orders", valid_order) == []


def test_valid_product(valid_product):
    assert v.validate_record("Products", valid_product) == []


def test_valid_employee(valid_employee):
    assert v.validate_record("Employees", valid_employee) == []


@pytest.mark.parametrize("table,record", [
    ("Categories", {"CategoryID": 1, "CategoryName": "Beverages", "Description": "Soft drinks"}),
    ("Customers", {"CustomerID": "ALFKI", "CompanyName": "Alfreds Futterkiste", "Region": None}),
    ("Region", {"RegionID": 1, "RegionDescription": "Eastern"}),
    ("Shippers", {"ShipperID": 1, "CompanyName": "Speedy Express", "Phone": "(503) 555-9831"}),
    ("Suppliers", {"SupplierID": 1, "CompanyName": "Exotic Liquids", "ContactName": "Charlotte Cooper"}),
    ("Territories", {"TerritoryID": 1581, "TerritoryDescription": "Westboro", "RegionID": 1}),
])
def test_valid_simple_entities(table, record):
    assert v.validate_record(table, record) == []


def test_extra_staging_columns_are_ignored(valid_order_detail):
    record = dict(valid_order_detail, loaded_at=datetime.now())
    assert v.validate_record("OrderDetails", record) == []
# ---------------------- Valid Records ----------------------


# ---------------------- Invalid Data Types ----------------------
def test_string_primary_key_is_rejected_in_strict_mode(valid_order_detail):
    errors = v.validate_record("OrderDetails", dict(valid_order_detail, OrderID="10248"))
    assert [e["field_name"] for e in errors] == ["OrderID"]


def test_float_quantity_is_rejected(valid_order_detail):
    errors = v.validate_record("OrderDetails", dict(valid_order_detail, Quantity=1.5))
    assert errors and errors[0]["field_name"] == "Quantity"


def test_date_as_text_is_rejected(valid_order):
    errors = v.validate_record("Orders", dict(valid_order, OrderDate="not a date"))
    assert any(e["field_name"] == "OrderDate" for e in errors)
# ---------------------- Invalid Data Types ----------------------


# ---------------------- Missing / NULL / Blank / Bad Format keys ----------------------
@pytest.mark.parametrize("table,record,field", [
    ("OrderDetails", {"ProductID": 1, "UnitPrice": Decimal("1"), "Quantity": 1, "Discount": Decimal("0")}, "OrderID"),
    ("Categories", {"CategoryID": None, "CategoryName": "X"}, "CategoryID"),
    ("Customers", {"CompanyName": "No key Ltd"}, "CustomerID"),
    ("Products", {"ProductID": 1, "ProductName": "X", "CategoryID": 1, "Discontinued": False}, "SupplierID"),
])
def test_missing_or_null_keys_are_rejected(table, record, field):
    errors = v.validate_record(table, record)
    assert field in [e["field_name"] for e in errors]


def test_blank_required_name_is_rejected():
    errors = v.validate_record("Shippers", {"ShipperID": 1, "CompanyName": "   "})
    assert errors[0]["field_name"] == "CompanyName"


def test_customer_id_must_be_five_characters():
    errors = v.validate_record("Customers", {"CustomerID": "ALF", "CompanyName": "Alfreds"})
    assert errors[0]["field_name"] == "CustomerID"
# ---------------------- Missing / NULL / Blank / Bad Format keys ----------------------


# ---------------------- Out of Range Values + Business Rules ----------------------
@pytest.mark.parametrize("field,value", [
    ("UnitPrice", Decimal("0")),
    ("UnitPrice", Decimal("-5")),
    ("Quantity", 0),
    ("Quantity", -3),
    ("Discount", Decimal("-0.01")),
    ("Discount", Decimal("1.01")),
])
def test_order_detail_domain_constraints(valid_order_detail, field, value):
    errors = v.validate_record("OrderDetails", dict(valid_order_detail, **{field: value}))
    assert [e["field_name"] for e in errors] == [field]


@pytest.mark.parametrize("discount", [Decimal("0"), Decimal("0.25"), Decimal("1")])
def test_discount_boundaries_are_valid(valid_order_detail, discount):
    assert v.validate_record("OrderDetails", dict(valid_order_detail, Discount=discount)) == []


def test_negative_product_stock_is_rejected(valid_product):
    errors = v.validate_record("Products", dict(valid_product, UnitsInStock=-1))
    assert errors[0]["field_name"] == "UnitsInStock"


def test_shipped_before_order_date_is_rejected(valid_order):
    errors = v.validate_record("Orders", dict(valid_order, ShippedDate=datetime(1996, 7, 1)))
    assert "ShippedDate is before OrderDate" in errors[0]["error_message"]


def test_required_before_order_date_is_rejected(valid_order):
    errors = v.validate_record("Orders", dict(valid_order, RequiredDate=datetime(1996, 6, 1)))
    assert "RequiredDate is before OrderDate" in errors[0]["error_message"]


def test_future_order_date_is_rejected(valid_order):
    future = datetime.now() + timedelta(days=30)
    errors = v.validate_record("Orders", dict(valid_order, OrderDate=future, RequiredDate=None, ShippedDate=None))
    assert "future" in errors[0]["error_message"]


def test_order_date_before_1900_is_rejected(valid_order):
    errors = v.validate_record("Orders", dict(valid_order, OrderDate=datetime(1850, 1, 1)))
    assert "before 1900" in errors[0]["error_message"]


def test_null_order_date_is_left_for_fact_error(valid_order):
    assert v.validate_record("Orders", dict(valid_order, OrderDate=None, CustomerID=None)) == []


def test_employee_birth_after_hire_is_rejected(valid_employee):
    errors = v.validate_record("Employees", dict(valid_employee, BirthDate=datetime(1995, 1, 1)))
    assert "BirthDate must be before HireDate" in errors[0]["error_message"]


def test_employee_cannot_report_to_self(valid_employee):
    errors = v.validate_record("Employees", dict(valid_employee, ReportsTo=2))
    assert "itself" in errors[0]["error_message"]
# ---------------------- Out of Range Values + Business Rules ----------------------


# ---------------------- Batch API ----------------------
def test_validate_records_splits_valid_and_invalid(valid_order_detail):
    bad = dict(valid_order_detail, staging_raw_id_sk=2, ProductID=42, Quantity=0)
    valid, errors = v.validate_records("OrderDetails", [valid_order_detail, bad])
    assert valid == [valid_order_detail]
    assert len(errors) == 1
    err = errors[0]
    assert err["staging_raw_id_sk"] == 2
    assert err["natural_key"] == "10248|42"
    assert err["field_name"] == "Quantity"
    assert '"Quantity": 0' in err["raw_record"]
# ---------------------- Batch API ----------------------


# ---------------------- Unknown Table Handling ----------------------
def test_unknown_table_raises():
    with pytest.raises(KeyError):
        v.validate_record("Invoices", {})
# ---------------------- Unknown Table Handling ----------------------
