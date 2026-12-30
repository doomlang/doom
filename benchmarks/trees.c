// Build and drop binary trees with 2 million nodes, 20 times.
#include <stdio.h>
#include <stdlib.h>

typedef struct Tree { struct Tree *left, *right; } Tree;

static Tree *build(int depth) {
    Tree *tree = malloc(sizeof(Tree));
    tree->left = depth ? build(depth - 1) : NULL;
    tree->right = depth ? build(depth - 1) : NULL;
    return tree;
}

static long count(const Tree *tree) {
    return 1 + (tree->left ? count(tree->left) : 0) + (tree->right ? count(tree->right) : 0);
}

static void drop(Tree *tree) {
    if (!tree) return;
    drop(tree->left);
    drop(tree->right);
    free(tree);
}

int main(void) {
    long total = 0;
    for (int i = 0; i < 20; i++) {
        Tree *tree = build(20);
        total += count(tree);
        drop(tree);
    }
    printf("%ld\n", total);
}
