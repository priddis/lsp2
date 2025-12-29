# Control Flow Testing Plan

## Overview
This plan outlines a comprehensive testing strategy for Java control flow features in the parser.

## 1. If/Else Statements

### Test Cases
- **Simple if statement** (no else)
  ```java
  if (x > 5) {
      x = 10;
  }
  ```

- **if-else statement**
  ```java
  if (x > 5) {
      x = 10;
  } else {
      x = 0;
  }
  ```

- **if-else if-else chain**
  ```java
  if (x > 10) {
      x = 10;
  } else if (x > 5) {
      x = 5;
  } else {
      x = 0;
  }
  ```

- **Nested if statements**
  ```java
  if (x > 5) {
      if (y < 10) {
          z = x + y;
      }
  }
  ```

- **If with single statement (no braces)**
  ```java
  if (x > 5)
      x = 10;
  ```

- **Complex conditions**
  ```java
  if (x > 5 && y < 10 || z == 0) {
      // body
  }
  ```

### Expected AST Structure
- IfStatement node containing:
  - Condition expression
  - Then-block (Block or Statement)
  - Optional else-block

---

## 2. For Loops

### Test Cases
- **Traditional for loop**
  ```java
  for (int i = 0; i < 10; i++) {
      sum += i;
  }
  ```

- **For loop with multiple initializers**
  ```java
  for (int i = 0, j = 10; i < j; i++, j--) {
      // body
  }
  ```

- **For loop with no initializer**
  ```java
  for (; i < 10; i++) {
      // body
  }
  ```

- **For loop with no update**
  ```java
  for (int i = 0; i < 10;) {
      i += 2;
  }
  ```

- **For loop with no condition**
  ```java
  for (int i = 0;; i++) {
      if (i > 100) break;
  }
  ```

- **Enhanced for loop (foreach)**
  ```java
  for (int item : array) {
      sum += item;
  }
  ```

- **Enhanced for with objects**
  ```java
  for (String str : stringList) {
      print(str);
  }
  ```

- **Nested for loops**
  ```java
  for (int i = 0; i < 10; i++) {
      for (int j = 0; j < 10; j++) {
          matrix[i][j] = i * j;
      }
  }
  ```

### Expected AST Structure
- ForStatement node containing:
  - Optional initializer(s)
  - Optional condition
  - Optional update expression(s)
  - Body (Block or Statement)
- EnhancedForStatement node containing:
  - Variable type and name
  - Iterable expression
  - Body

---

## 3. While Loops

### Test Cases
- **Simple while loop**
  ```java
  while (i < 10) {
      sum += i;
      i++;
  }
  ```

- **While with no braces**
  ```java
  while (i < 10)
      i++;
  ```

- **While with complex condition**
  ```java
  while (x > 0 && !done) {
      x--;
  }
  ```

- **Nested while loops**
  ```java
  while (i < 10) {
      while (j < 10) {
          j++;
      }
      i++;
  }
  ```

- **While with break**
  ```java
  while (true) {
      if (condition) break;
  }
  ```

### Expected AST Structure
- WhileStatement node containing:
  - Condition expression
  - Body (Block or Statement)

---

## 4. Do-While Loops

### Test Cases
- **Simple do-while loop**
  ```java
  do {
      sum += i;
      i++;
  } while (i < 10);
  ```

- **Do-while with no braces** (body is single statement)
  ```java
  do
      i++;
  while (i < 10);
  ```

- **Do-while with complex condition**
  ```java
  do {
      x--;
  } while (x > 0 && attempts < 5);
  ```

### Expected AST Structure
- DoWhileStatement node containing:
  - Body (Block or Statement)
  - Condition expression

---

## 5. Switch Statements

### Test Cases
- **Basic switch with cases**
  ```java
  switch (day) {
      case 1:
          print("Monday");
          break;
      case 2:
          print("Tuesday");
          break;
      default:
          print("Other");
  }
  ```

- **Switch with fall-through**
  ```java
  switch (x) {
      case 1:
      case 2:
          result = "small";
          break;
      case 3:
          result = "large";
  }
  ```

- **Switch with multiple statements per case**
  ```java
  switch (type) {
      case A:
          x = 1;
          y = 2;
          break;
      case B:
          x = 3;
          y = 4;
          break;
  }
  ```

- **Switch with no default**
  ```java
  switch (x) {
      case 1:
          result = "one";
          break;
  }
  ```

- **Nested switch**
  ```java
  switch (outer) {
      case 1:
          switch (inner) {
              case 1:
                  x = 1;
                  break;
          }
          break;
  }
  ```

### Expected AST Structure
- SwitchStatement node containing:
  - Expression
  - List of SwitchCase nodes, each containing:
    - Case value(s) or default marker
    - Statements

---

## 6. Break and Continue Statements

### Test Cases
- **Break in for loop**
  ```java
  for (int i = 0; i < 100; i++) {
      if (i == 50) break;
  }
  ```

- **Break in while loop**
  ```java
  while (true) {
      if (condition) break;
  }
  ```

- **Break in switch**
  ```java
  switch (x) {
      case 1:
          process();
          break;
  }
  ```

- **Continue in for loop**
  ```java
  for (int i = 0; i < 10; i++) {
      if (i % 2 == 0) continue;
      sum += i;
  }
  ```

- **Continue in while loop**
  ```java
  while (i < 100) {
      if (skip(i)) {
          i++;
          continue;
      }
      process(i);
      i++;
  }
  ```

- **Labeled break** (optional)
  ```java
  outer: for (int i = 0; i < 10; i++) {
      for (int j = 0; j < 10; j++) {
          if (found) break outer;
      }
  }
  ```

- **Labeled continue** (optional)
  ```java
  outer: for (int i = 0; i < 10; i++) {
      for (int j = 0; j < 10; j++) {
          if (condition) continue outer;
      }
  }
  ```

### Expected AST Structure
- BreakStatement node (optionally with label)
- ContinueStatement node (optionally with label)

---

## 7. Complex Combinations

### Test Cases
- **If with nested loops**
  ```java
  if (enabled) {
      for (int i = 0; i < 10; i++) {
          while (condition) {
              process();
          }
      }
  }
  ```

- **Switch with loops inside**
  ```java
  switch (mode) {
      case FAST:
          for (int i = 0; i < items.length; i++) {
              process(items[i]);
          }
          break;
  }
  ```

- **Multiple break/continue in different scopes**
  ```java
  for (int i = 0; i < 10; i++) {
      if (i % 2 == 0) continue;
      for (int j = 0; j < 10; j++) {
          if (data[i][j] == target) break;
      }
  }
  ```

---

## Implementation Strategy

1. **Phase 1**: test if/else statements
2. **Phase 2**: test for loops (traditional first, then enhanced)
3. **Phase 3**: test while and do-while loops
4. **Phase 4**: test switch statements
5. **Phase 5**: test break and continue
6. **Phase 6**: Test complex combinations and edge cases
