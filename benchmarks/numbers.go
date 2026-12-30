// Sort 10 million numbers.
package main

import (
	"fmt"
	"slices"
)

func main() {
	v := []uint64{}
	var s uint64 = 1
	for i := 0; i < 10000000; i++ {
		s = s*6364136223846793005 + 1442695040888963407
		v = append(v, s>>20)
	}
	slices.Sort(v)
	fmt.Println(v[0], v[5000000])
}
