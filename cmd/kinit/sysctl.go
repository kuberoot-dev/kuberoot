package main

import (
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"sort"
	"strings"
)

// procSys is where kernel parameters are written; tests point it elsewhere.
var procSys = "/proc/sys"

// applySysctls sets the kernel parameters of the distribution profile. A
// parameter that cannot be set (one the kernel was built without, say) is
// reported and the others are still set: stopping at the first failure
// would leave whichever parameters the map's random order put after it
// unset, a different set on every boot.
func applySysctls(sysctls map[string]string) error {
	keys := make([]string, 0, len(sysctls))
	for key := range sysctls {
		keys = append(keys, key)
	}
	sort.Strings(keys)
	var errs []error
	for _, key := range keys {
		path := filepath.Join(procSys, strings.ReplaceAll(key, ".", "/"))
		if err := os.WriteFile(path, []byte(sysctls[key]), 0o644); err != nil {
			errs = append(errs, fmt.Errorf("sysctl %s: %w", key, err))
		}
	}
	return errors.Join(errs...)
}
