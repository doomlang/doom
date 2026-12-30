// Write 5 million lines, split them into words, and add up the numbers.
package main

import (
	"fmt"
	"strconv"
	"strings"
)

func main() {
	var out strings.Builder
	for i := 0; i < 5000000; i++ {
		out.WriteString("item ")
		out.WriteString(strconv.Itoa(i))
		out.WriteString(" has value ")
		out.WriteString(strconv.Itoa(i * 7))
		out.WriteString("\n")
	}
	total, sum := 0, uint64(0)
	for line := range strings.Lines(out.String()) {
		for word := range strings.SplitSeq(strings.TrimSuffix(line, "\n"), " ") {
			total++
			// Failed attempts create an error, so look at the first byte.
			if word[0] < '0' || word[0] > '9' {
				continue
			}
			if n, err := strconv.ParseUint(word, 10, 64); err == nil {
				sum += n
			}
		}
	}
	fmt.Println(out.Len(), total, sum)
}
