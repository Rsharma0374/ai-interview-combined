# Convenience commands. Voice input requires running the .app bundle (`make run`).
.PHONY: run run-debug app app-debug test clean help

help:
	@echo "make run        Build the .app (release) and open it  ← use this for voice"
	@echo "make run-debug  Same, with a debug build (faster compile)"
	@echo "make app        Build the .app without opening it"
	@echo "make test       Run the unit tests"
	@echo "make clean      Remove build products"

run:
	./scripts/run-app.sh

run-debug:
	./scripts/run-app.sh --debug

app:
	./scripts/build-app.sh

app-debug:
	./scripts/build-app.sh --debug

test:
	./scripts/test.sh

clean:
	rm -rf build .build
