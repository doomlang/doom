// Sort 5 million pairs by their first number and keep the order of equal ones.
package main

import (
	"cmp"
	"fmt"
	"slices"
)

type pair struct{ key, value uint64 }

func main() {
	items := []pair{}
	state := uint64(1)
	for i := uint64(0); i < 5000000; i++ {
		state = state*6364136223846793005 + 1442695040888963407
		items = append(items, pair{state >> 20, i})
	}
	slices.SortStableFunc(items, func(a, b pair) int { return cmp.Compare(a.key, b.key) })
	fmt.Println(items[0].key, items[2500000].key)
}
