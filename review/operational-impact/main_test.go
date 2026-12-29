// SPDX-License-Identifier: BSD-2-Clause
package main

import (
	"os"
	"strings"
	"testing"
)

func TestSyntheticExample(t *testing.T) {
	f, err := os.Open("synthetic.csv")
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	got, err := compare(f)
	if err != nil || got.Kind != "synthetic" || got.Deterrence != "not_established" ||
		got.Baseline.Rate != 4 || got.Managed.Rate != 3.0303 ||
		got.LossDifference != 48000 || got.ExtraCost != 70000 || got.Net != -22000 {
		t.Fatalf("unexpected example result %+v, %v", got, err)
	}
}

func TestExposureAndCosts(t *testing.T) {
	// Synthetic data exercises input validation for the observed format too.
	for _, trial := range []struct {
		base, managed string
		net           float64
	}{
		{"60,0,2,100,1,10,0,0", "120,0,4,200,2,20,0,0", 0},
		{"60,0,2,100,0,0,0,0", "60,30,1,50,0,0,25,0", -25},
		{"60,0,0,0,0,0,0,0", "60,0,0,0,0,0,0,0", 0},
		{"60,0,1,100,0,0,0,0", "60,0,0,0,0,0,0,5", 95},
	} {
		input := header + "\nobserved,baseline," + trial.base + "\nobserved,managed," + trial.managed
		got, err := compare(strings.NewReader(input))
		if err != nil || got.Net != trial.net || got.Deterrence != "not_established" {
			t.Fatalf("unexpected difference %+v, %v", got, err)
		}
	}
}

func TestRejectInvalidInput(t *testing.T) {
	base := header + "\nsynthetic,baseline,60,0,0,0,0,0,0,0\n"
	valid := base + "synthetic,managed,60,0,0,0,0,0,0,0"
	for _, input := range []string{
		"", base, valid + ",unexpected", valid + "\nextra",
		strings.Replace(valid, "synthetic", "observed", 1),
		strings.Replace(valid, "baseline", "managed", 1),
		base + "synthetic,managed,-1,0,0,0,0,0,0,0",
		base + "synthetic,managed,60,60,0,0,0,0,0,0",
		base + "synthetic,managed,60,0,0,1,0,0,0,0",
		base + "synthetic,managed,60,0,0,0,0,1,0,0",
		base + "synthetic,managed,60,0,0,0,0,0,1,0",
		base + "synthetic,managed,60,0,0,0,0,0,0,NaN",
	} {
		if _, err := compare(strings.NewReader(input)); err == nil {
			t.Error("invalid input was accepted")
		}
	}
}
