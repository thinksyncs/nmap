// SPDX-License-Identifier: BSD-2-Clause

// Compare two reviewed aggregates offline. Never ingest logs or identifiers.
package main

import (
	"encoding/csv"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"math"
	"os"
	"strconv"
	"strings"
)

const header = "kind,group,scheduled_minutes,downtime_minutes,confirmed_incidents,incident_loss_yen,staff_minutes,staff_cost_yen,downtime_cost_yen,other_cost_yen"

type period struct {
	Scheduled float64 `json:"scheduled_minutes"`
	Online    float64 `json:"online_minutes"`
	Incidents float64 `json:"confirmed_incidents"`
	Rate      float64 `json:"incidents_per_1000_online_hours"`
	Loss      float64 `json:"incident_loss_yen"`
	Staff     float64 `json:"staff_minutes"`
	Cost      float64 `json:"operating_cost_yen"`
}

type report struct {
	Kind           string  `json:"input_kind"`
	Deterrence     string  `json:"causal_deterrence"`
	Baseline       period  `json:"baseline"`
	Managed        period  `json:"managed"`
	LossDifference float64 `json:"exposure_adjusted_loss_reduction_yen"`
	ExtraCost      float64 `json:"additional_operating_cost_yen"`
	Net            float64 `json:"estimated_net_difference_yen"`
}

func readPeriod(r *csv.Reader, group string) (period, string, error) {
	row, err := r.Read()
	if err != nil || row[1] != group || (row[0] != "synthetic" && row[0] != "observed") {
		return period{}, "", fmt.Errorf("expected one synthetic or observed %s row", group)
	}
	var n [8]float64
	for i, value := range row[2:] {
		number, err := strconv.ParseUint(value, 10, 53)
		if err != nil {
			return period{}, "", fmt.Errorf("%s column %d must be a nonnegative integer", group, i+3)
		}
		n[i] = float64(number)
	}
	scheduled, down, count, loss, staff, wages, outage, other := n[0], n[1], n[2], n[3], n[4], n[5], n[6], n[7]
	if down >= scheduled || (count == 0 && loss != 0) || (down == 0 && outage != 0) || (staff == 0 && wages != 0) {
		return period{}, "", fmt.Errorf("%s needs positive online time and consistent counts and costs", group)
	}
	online := scheduled - down
	return period{
		Scheduled: scheduled, Online: online, Incidents: count,
		Rate: math.Round(60000*count/online*10000) / 10000,
		Loss: loss, Staff: staff, Cost: wages + outage + other,
	}, row[0], nil
}

func compare(in io.Reader) (report, error) {
	r := csv.NewReader(in)
	fields, err := r.Read()
	if err != nil || len(fields) != 10 || strings.Join(fields, ",") != header {
		return report{}, errors.New("use the CSV header in synthetic.csv")
	}
	base, kind, err := readPeriod(r, "baseline")
	if err != nil {
		return report{}, err
	}
	managed, secondKind, err := readPeriod(r, "managed")
	if err != nil {
		return report{}, err
	}
	if _, err := r.Read(); err != io.EOF || kind != secondKind {
		return report{}, errors.New("provide exactly two rows of the same kind")
	}

	// An unavailable service has less exposure. Do not count that reduction
	// as an avoided incident. Operating costs accrue even during downtime.
	loss := base.Loss*(managed.Online/base.Online) - managed.Loss
	cost := managed.Cost - base.Cost*(managed.Scheduled/base.Scheduled)
	return report{
		Kind: kind, Deterrence: "not_established", Baseline: base, Managed: managed,
		LossDifference: math.Round(loss), ExtraCost: math.Round(cost), Net: math.Round(loss - cost),
	}, nil
}

func main() {
	result, err := compare(os.Stdin)
	if err == nil {
		out := json.NewEncoder(os.Stdout)
		out.SetIndent("", "  ")
		err = out.Encode(result)
	}
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}
