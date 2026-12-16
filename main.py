from __future__ import annotations

import argparse
import sys

import utils
from pipeline_dimensional_data.flow import DimensionalDataFlow


def _date_arg(value: str):
    try:
        return utils.parse_date(value)
    except ValueError as exc:
        raise argparse.ArgumentTypeError(str(exc)) from exc


def parse_args(argv=None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="DS 206 Group 2 - ORDER_DDS dimensional data pipeline")
    parser.add_argument("--start_date", required=True, type=_date_arg, help="Fact window start, YYYY-MM-DD")
    parser.add_argument("--end_date", required=True, type=_date_arg, help="Fact window end, YYYY-MM-DD")
    parser.add_argument("--config", default=None, help="Path to sql_server_config.cfg")
    parser.add_argument("--raw_data", default=None, help="Path to raw_data_source.xlsx")
    args = parser.parse_args(argv)
    if args.start_date > args.end_date:
        parser.error("--start_date must be on or before --end_date")
    return args


def main(argv=None) -> int:
    args = parse_args(argv)
    flow = DimensionalDataFlow(config_path=args.config, raw_data_path=args.raw_data)
    result = flow.exec(args.start_date, args.end_date)

    print(f"\nexecution_id: {result['execution_id']}")
    print(f"status:       {result.get('status', 'FAILED')}")
    for name, task in result.get("tasks", {}).items():
        state = "SKIPPED" if task.get("skipped") else ("SUCCESS" if task.get("success") else "FAILED")
        print(f"  {name:<24} {state:<8} read={task.get('rows_read', 0):<5} ins={task.get('rows_inserted', 0):<5} "
              f"upd={task.get('rows_updated', 0):<5} del={task.get('rows_deleted', 0):<5} "
              f"quarantined={task.get('rows_quarantined', 0)}")
    if result.get("error"):
        print(f"error:        {result['error']}")
    return 0 if result["success"] else 1


if __name__ == "__main__":
    sys.exit(main())
