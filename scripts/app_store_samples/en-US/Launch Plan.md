# Launch Plan

Everything needed to get the fall issue out the door.

## Schedule

```mermaid
graph LR
  A[Draft] -->|Edit| B[Proof]
  B -->|Sign off| C[Print]
  C --> D((Launch))
```

## Budget

| Item | Cost |
| :--- | ---: |
| Printing, 500 copies | $1,150 |
| Shipping | $320 |
| Launch party | $480 |

$$
\text{cost per copy} = \frac{1150 + 320 + 480}{500} = 3.90
$$

## A snippet for the mail merge

```swift
let greeting = "Dear \(reader.firstName),"
print(greeting)
```

> [!TIP]
> Order the paper stock before **Friday**. Prices go up after that.
