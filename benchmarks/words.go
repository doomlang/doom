// Count the words of a text with 5 million words and sort them.
package main

import (
	"fmt"
	"sort"
	"strconv"
	"strings"
)

type entry struct {
	word  string
	count int64
}

func main() {
	state := uint64(1)
	var builder strings.Builder
	for i := 0; i < 5000000; i++ {
		state = state * 48271 % 2147483647
		// Small numbers are more frequent.
		limit := state/200000%200000 + 1
		builder.WriteString("w")
		builder.WriteString(strconv.FormatUint(state%limit, 10))
		builder.WriteString(" ")
	}
	text := builder.String()
	counts := map[string]int64{}
	for word := range strings.SplitSeq(text, " ") {
		counts[word]++
	}
	list := make([]entry, 0, len(counts))
	for word, count := range counts {
		list = append(list, entry{word, count})
	}
	sort.Slice(list, func(i, j int) bool {
		if list[i].count != list[j].count {
			return list[i].count > list[j].count
		}
		return list[i].word < list[j].word
	})
	fmt.Println(len(list))
	for _, item := range list[:5] {
		fmt.Println(item.word, item.count)
	}
}
