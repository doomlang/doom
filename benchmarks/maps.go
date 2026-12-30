// Count 20 million numbers in a map with a million entries.
package main

import "fmt"

func main() {
	c := map[uint64]uint64{}
	var s uint64 = 1
	for i := 0; i < 20000000; i++ {
		s = s*6364136223846793005 + 1442695040888963407
		c[(s>>33)%1000000]++
	}
	var m uint64
	for _, v := range c {
		if v > m {
			m = v
		}
	}
	fmt.Println(len(c), m)
}
