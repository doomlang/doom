// Build and drop binary trees with 2 million nodes, 20 times.
package main

import "fmt"

type Tree struct{ left, right *Tree }

func build(depth int) *Tree {
	if depth == 0 {
		return &Tree{}
	}
	return &Tree{build(depth - 1), build(depth - 1)}
}

func count(tree *Tree) int64 {
	total := int64(1)
	if tree.left != nil {
		total += count(tree.left)
	}
	if tree.right != nil {
		total += count(tree.right)
	}
	return total
}

func main() {
	total := int64(0)
	for i := 0; i < 20; i++ {
		total += count(build(20))
	}
	fmt.Println(total)
}
