# Product CRUD

API quản lý sản phẩm dùng Java 21, Spring Boot 3.5, Maven và H2. Mỗi sản phẩm có ID tự sinh, tên tối đa 120 ký tự, giá không âm với tối đa 2 chữ số thập phân và tồn kho là số nguyên không âm.

## Chạy local

Trong IntelliJ, mở `pom.xml` bằng **Open as Project**, đồng bộ Maven, rồi chạy `ProductLabApplication`. Nếu cấu hình Run trước đó có các biến `SPRING_DATASOURCE_*`, `SPRING_PROFILES_ACTIVE` hoặc `SERVER_PORT` cho PostgreSQL, xóa các biến đó để dùng cấu hình mặc định.

```bash
mvn spring-boot:run
```

API mặc định chạy ở `http://localhost:8080`. H2 chạy trong bộ nhớ của ứng dụng, không cần Docker. Dữ liệu H2 mất khi dừng ứng dụng.

## Thử API

Tạo sản phẩm và lấy `id` từ JSON trả về (HTTP 201).

```bash
curl -i -X POST http://localhost:8080/products \
  -H 'Content-Type: application/json' \
  -d '{"name":"iPhone","price":10000000,"stock":10}'
```

Thay `1` bằng ID thực tế. Mỗi lần gọi GET theo ID, log backend có `DB_READ product id=...` và SQL SELECT. GET danh sách ghi `DB_READ all products`.

```bash
PRODUCT_ID=1
curl -i "http://localhost:8080/products/$PRODUCT_ID"
curl -i "http://localhost:8080/products/$PRODUCT_ID"

curl -i -X PUT "http://localhost:8080/products/$PRODUCT_ID" \
  -H 'Content-Type: application/json' \
  -d '{"name":"iPhone","price":15000000,"stock":10}'
curl -i "http://localhost:8080/products/$PRODUCT_ID"
curl -i http://localhost:8080/products

curl -i -X DELETE "http://localhost:8080/products/$PRODUCT_ID"
curl -i "http://localhost:8080/products/$PRODUCT_ID"

curl -i -X POST http://localhost:8080/products \
  -H 'Content-Type: application/json' \
  -d '{"name":"","price":-1,"stock":-1}'
```

PUT và GET tiếp theo trả giá mới. DELETE trả 204. GET sau khi xóa trả 404. POST dữ liệu sai trả 400. Các thao tác ghi dùng transaction mặc định của Spring Data JPA.

## Build

```bash
mvn -DskipTests package
```

## Chạy với PostgreSQL

```bash
docker compose up -d
docker compose exec postgres pg_isready -h 127.0.0.1 -U labuser -d productlab
SPRING_PROFILES_ACTIVE=postgres mvn spring-boot:run
docker compose down
```

Chờ `accepting connections` trước khi chạy backend. Nếu cổng 5432 bận, dùng `POSTGRES_PORT=15432 docker compose up -d` và thêm `SPRING_DATASOURCE_URL=jdbc:postgresql://localhost:15432/productlab` khi chạy backend.

`docker compose down` giữ dữ liệu PostgreSQL. Khi muốn xóa toàn bộ dữ liệu local của project này, chạy `docker compose down -v`.
