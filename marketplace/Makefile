# The kuberoot catalog for Cozystack. See README.md.
COZYPKG ?= cozypkg

.PHONY: check validate gen vendor site lab-test

check:            ## the catalog's own checks, mistakes included
	python3 tools/check.py
	python3 tools/check-injection.py --values '{"cluster":"c"}' repos/*/packages/apps/*/

validate:         ## Cozystack's validator
	$(COZYPKG) validate repos/kuberoot

gen:              ## catalog entries from the charts
	python3 tools/gen-appdefs.py repos/kuberoot/packages/system/kuberoot-rd

vendor:           ## the copy of kubepkg's chart is the published one
	tools/vendor-kubepkg.sh

site:             ## handbook and labs, in _output/site
	labs/build.sh all

lab-test: site    ## every lab solved, and solved wrongly, in a browser
	labs/tests/run.sh
