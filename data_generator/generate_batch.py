import csv, os, random
from datetime import date, timedelta

random.seed(42)
OUT = "data"
os.makedirs(OUT, exist_ok=True)

N_CUSTOMERS, N_PRODUCTS, N_ORDERS = 5000, 200, 100000
cities = ["Hyderabad", "Bengaluru", "Chennai", "Mumbai", "Delhi",
          "Pune", "Kolkata", "Vijayawada", "Visakhapatnam", "Ahmedabad"]
categories = ["Electronics", "Fashion", "Home", "Books",
              "Beauty", "Sports", "Grocery", "Toys"]
first = ["Aarav", "Vivaan", "Ananya", "Diya", "Rohan", "Sneha", "Karthik", "Meera", "Arjun", "Priya"]
last = ["Sharma", "Reddy", "Varma", "Rao", "Patel", "Nair", "Singh", "Gupta", "Iyer", "Kumar"]
statuses = ["delivered", "shipped", "cancelled", "returned", "pending"]
weights = [70, 10, 8, 5, 7]
start = date(2025, 1, 1)

# customers (about 1% have a missing city, on purpose, for ETL cleaning)
with open(f"{OUT}/customers.csv", "w", newline="") as f:
    w = csv.writer(f)
    w.writerow(["customer_id", "name", "city", "signup_date"])
    for i in range(1, N_CUSTOMERS + 1):
        city = "" if random.random() < 0.01 else random.choice(cities)
        w.writerow([i, f"{random.choice(first)} {random.choice(last)}", city,
                    start + timedelta(days=random.randint(0, 300))])

# products
prices = {}
with open(f"{OUT}/products.csv", "w", newline="") as f:
    w = csv.writer(f)
    w.writerow(["product_id", "name", "category", "price"])
    for i in range(1, N_PRODUCTS + 1):
        cat = random.choice(categories)
        prices[i] = round(random.uniform(99, 4999), 2)
        w.writerow([i, f"{cat} Item {i}", cat, prices[i]])

# orders and order_items (about 0.5% duplicate order rows, on purpose)
with open(f"{OUT}/orders.csv", "w", newline="") as fo, \
     open(f"{OUT}/order_items.csv", "w", newline="") as fi:
    wo, wi = csv.writer(fo), csv.writer(fi)
    wo.writerow(["order_id", "customer_id", "order_date", "status", "total_amount"])
    wi.writerow(["order_id", "product_id", "quantity", "unit_price"])
    for oid in range(1, N_ORDERS + 1):
        total = 0
        for _ in range(random.randint(1, 4)):
            pid = random.randint(1, N_PRODUCTS)
            qty = random.randint(1, 3)
            total += qty * prices[pid]
            wi.writerow([oid, pid, qty, prices[pid]])
        row = [oid, random.randint(1, N_CUSTOMERS),
               start + timedelta(days=random.randint(0, 330)),
               random.choices(statuses, weights)[0], round(total, 2)]
        wo.writerow(row)
        if random.random() < 0.005:
            wo.writerow(row)

print("Done: files written to", OUT)