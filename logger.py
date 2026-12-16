from __future__ import annotations

import logging
from pathlib import Path

LOG_DIR = Path(__file__).resolve().parent / "logs"
LOG_FILE = LOG_DIR / "logs_dimensional_data_pipeline.txt"
LOG_FORMAT = "%(asctime)s | %(levelname)-8s | %(execution_id)s | %(name)s | %(message)s"
DATE_FORMAT = "%Y-%m-%d %H:%M:%S"
_LOGGER_NAME = "dimensional_data_pipeline"


class _ExecutionIdFilter(logging.Filter):

    def filter(self, record: logging.LogRecord) -> bool:
        if not hasattr(record, "execution_id"):
            record.execution_id = "-"
        return True


def _base_logger(log_file: Path) -> logging.Logger:
    logger = logging.getLogger(_LOGGER_NAME)
    logger.setLevel(logging.INFO)
    logger.propagate = False
    target = str(Path(log_file).resolve())
    has_file = any(isinstance(h, logging.FileHandler) and h.baseFilename == target for h in logger.handlers)
    if not has_file:
        for handler in [h for h in logger.handlers if isinstance(h, logging.FileHandler)]:
            logger.removeHandler(handler)
            handler.close()
        Path(log_file).parent.mkdir(parents=True, exist_ok=True)
        file_handler = logging.FileHandler(log_file, encoding="utf-8")
        file_handler.setFormatter(logging.Formatter(LOG_FORMAT, DATE_FORMAT))
        file_handler.addFilter(_ExecutionIdFilter())
        logger.addHandler(file_handler)
    if not any(type(h) is logging.StreamHandler for h in logger.handlers):
        console = logging.StreamHandler()
        console.setFormatter(logging.Formatter(LOG_FORMAT, DATE_FORMAT))
        console.addFilter(_ExecutionIdFilter())
        logger.addHandler(console)
    return logger


def get_logger(execution_id: str | None = None, name: str = "flow",
               log_file: Path | str | None = None) -> logging.LoggerAdapter:
    base = _base_logger(Path(log_file or LOG_FILE))
    child = base.getChild(name) if name else base
    return logging.LoggerAdapter(child, {"execution_id": execution_id or "-"})
