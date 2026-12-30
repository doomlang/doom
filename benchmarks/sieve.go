// Primes up to 50 million.
package main

import "fmt"

func main() {
	const limit = 50000000
	composite := make([]bool, limit+1)
	count := 0
	for i := 2; i <= limit; i++ {
		if composite[i] {
			continue
		}
		count++
		for multiple := i * i; multiple <= limit; multiple += i {
			composite[multiple] = true
		}
	}
	fmt.Println(count)
}
