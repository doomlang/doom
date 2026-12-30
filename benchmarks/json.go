// Read and write 500,000 JSON objects three times.
package main

import (
	"encoding/json"
	"fmt"
	"strings"
)

func main() {
	var b strings.Builder
	b.WriteString("[")
	for i := 0; i < 500000; i++ {
		if i > 0 {
			b.WriteString(",")
		}
		fmt.Fprintf(&b, `{"id":%d,"name":"user %d","score":%d.5,"tags":["a","b"],"ok":true}`, i, i, i)
	}
	b.WriteString("]")
	t := 0.0
	for r := 0; r < 3; r++ {
		var a []any
		if e := json.Unmarshal([]byte(b.String()), &a); e != nil {
			panic(e)
		}
		for _, x := range a {
			t += x.(map[string]any)["score"].(float64)
		}
		o, _ := json.Marshal(a)
		t += float64(len(o))
	}
	fmt.Println(int64(t))
}
