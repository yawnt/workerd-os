PLATFORM ?= linux/amd64
DIST_DIR ?= dist

.PHONY: build verify clean

build:
	mkdir -p $(DIST_DIR)
	docker build --platform $(PLATFORM) \
		--output type=local,dest=$(DIST_DIR) \
		-f Containerfile .

verify:
	./scripts/verify-iso.sh

clean:
	rm -rf $(DIST_DIR)
