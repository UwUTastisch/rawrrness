package render

import (
	"strings"
	"testing"
)

// Full units are covered by the golden files in internal/plan/testdata.

func TestPercentIsEscaped(t *testing.T) {
	got := BrokerService("/home/me/100%/bin/rawrr")
	if !strings.Contains(got, "ExecStart=/home/me/100%%/bin/rawrr serve-broker %i") {
		t.Errorf("specifier not escaped, or %%i lost:\n%s", got)
	}
}

func TestEnforcedOpencodeDisablesSharing(t *testing.T) {
	if !strings.Contains(EnforcedOpencode(), `"share": "disabled"`) {
		t.Error(`enforced config must contain "share": "disabled"`)
	}
}
