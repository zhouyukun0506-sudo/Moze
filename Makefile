.PHONY: check
check:
	python3 -B tools/check-source.py
	python3 -B tools/bootstrap-public-inputs.py
	python3 -B android/scripts/check-channel-parity.py
	bash android/scripts/verify-native-bridges.sh
	python3 -B android/scripts/test-community-runtime.py
	@set -e; for suite in channel-parity community-runtime-guard paired-release release-runtime local-candidate; do \
		python3 -B android/scripts/tests/test-$$suite.py; \
	done
