import logging


def main() -> None:
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(name)s: %(message)s")
    logging.getLogger(__name__).info(
        "Finance Tracker bot scaffold initialized; Telegram polling is not configured."
    )


if __name__ == "__main__":
    main()
