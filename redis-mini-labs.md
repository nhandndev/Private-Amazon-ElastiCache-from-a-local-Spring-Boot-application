# Redis Mini Labs — Docker Local → AWS Cloud

**Mục tiêu:** thực hành Redis từ góc nhìn Backend Engineer với Spring Boot/Shopcore. Không cần microservices, Kafka hay Kubernetes. Lab 1 khoảng 45–60 phút; Lab 2 khoảng 45–75 phút (thời lượng học tham khảo).

## Lab 01 — Redis trên Docker

### 1. Kiến trúc

```mermaid
flowchart LR
  Client --> Spring[Spring Boot]
  Spring --> Redis[Redis container]
  Spring --> PG[(PostgreSQL)]
  Insight[Redis Insight] --> Redis
  Redis --- Volume[(Named Volume)]
```

### 2. Tự tạo môi trường

Yêu cầu: Docker Desktop, Docker Compose, terminal. Tạo thư mục `redis-lab`, tạo `compose.yaml`:

```yaml
services:
  redis:
    image: redis:7.4
    command: ["redis-server", "--appendonly", "yes"]
    ports:
      - "127.0.0.1:6379:6379"
    volumes:
      - redis-data:/data
  redis-insight:
    image: redis/redisinsight:latest
    ports:
      - "127.0.0.1:5540:5540"
    volumes:
      - insight-data:/data
volumes:
  redis-data:
  insight-data:
```

```bash
docker compose up -d
docker compose ps
docker compose logs redis
docker volume ls
docker compose exec redis redis-cli PING
```

Kết quả mong đợi: `PONG`. Port chỉ được publish trên loopback của máy; cấu hình này không dùng password và chỉ dành cho lab local.

**Câu hỏi:** `redis-data:/data` bên nào là Volume, bên nào là Container? Tại sao có `volumes` ở cuối file? Tại sao Redis Insight có Volume riêng? AOF có tác dụng gì mà Volume đơn thuần không làm được?

### 3. Redis CLI — Key, Value, TTL

```bash
docker compose exec redis redis-cli
```

Trong Redis CLI:

```redis
PING
SET products:1 '{"id":1,"name":"iPhone","price":10000000}'
GET products:1
EXISTS products:1
TYPE products:1
SET products:2 '{"id":2,"name":"Samsung"}' EX 60
TTL products:2
TTL products:1
SCAN 0 MATCH products:* COUNT 100
DEL products:1
GET products:1
```

Kỳ vọng: `EXISTS` trả 1 trước khi xóa; `TYPE` là string; TTL giảm dần; -1 nghĩa là chưa đặt hạn, -2 nghĩa là key không tồn tại. `GET` sau DEL trả nil. Nếu SCAN trả cursor khác 0, tiếp tục SCAN với cursor đó. Redis không tự hiểu JSON string là một object Java.

Bài tập: lưu một user, hai product; đặt TTL 15 giây cho user; đọc lại sau khi hết hạn. Giải thích vì sao `users:1` khác `products:1`.

### 4. Redis Insight

Mở http://localhost:5540 → Add database → Host `redis`, Port `6379`, không password (lab local). Host là tên service trong Compose, không phải localhost của Redis Insight container.

- Tạo key `lab:insight` trong CLI và kiểm tra Browser.
- Quan sát Value, Type, TTL.
- Xóa đúng key lab bằng GUI và kiểm tra lại CLI.
- Thử Workbench với `GET`, `TTL`, `SCAN`.

### 5. Kiểm chứng persistence

```bash
docker compose exec redis redis-cli SET lab:persist hello
docker compose down
docker compose up -d
docker compose exec redis redis-cli GET lab:persist
```

Kỳ vọng: `hello`. AOF ghi các thao tác thay đổi dữ liệu xuống file; Named Volume giữ file sau khi container bị xóa. Không dùng `down -v` ở bước này.

### 6. Tích hợp Spring Boot 3.x (Shopcore)

Giả định project đã có Spring Web, JPA, PostgreSQL và ProductRepository. Đây là phần bổ sung vào project hiện có, không phải một project Java độc lập. Thêm Maven dependencies (version do Spring Boot parent/BOM quản lý):

```xml
<dependency>
    <groupId>org.springframework.boot</groupId>
    <artifactId>spring-boot-starter-cache</artifactId>
</dependency>
<dependency>
    <groupId>org.springframework.boot</groupId>
    <artifactId>spring-boot-starter-data-redis</artifactId>
</dependency>
```

`application-local.yml`:

```yaml
spring:
  data:
    redis:
      host: localhost
      port: 6379
      timeout: 2s
  cache:
    type: redis
    redis:
      time-to-live: 60s
      cache-null-values: false
```

Nếu Spring Boot cũng chạy cùng Compose network, thay `localhost` bằng `redis`. Chạy app với profile local. Thêm config (Spring Boot 3.x / Jackson 2):

```java
import java.time.Duration;
import org.springframework.cache.annotation.EnableCaching;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Configuration;
import org.springframework.data.redis.cache.RedisCacheConfiguration;
import org.springframework.data.redis.serializer.GenericJackson2JsonRedisSerializer;
import org.springframework.data.redis.serializer.RedisSerializationContext;

@Configuration
@EnableCaching
public class CacheConfig {
    @Bean
    RedisCacheConfiguration redisCacheConfiguration() {
        return RedisCacheConfiguration.defaultCacheConfig()
            .entryTtl(Duration.ofSeconds(60))
            .disableCachingNullValues()
            .serializeValuesWith(
                RedisSerializationContext.SerializationPair.fromSerializer(
                    new GenericJackson2JsonRedisSerializer()));
    }
}
```

TTL và null policy được đặt trực tiếp trong bean để rõ ràng; nếu dùng bean này, thay TTL tại bean thay vì kỳ vọng property TTL ghi đè. JSON serializer không cần `implements Serializable`; cấu hình này dành cho Redis tin cậy của lab, không dùng dữ liệu Redis từ nguồn không tin cậy. Serializer có thể thêm metadata kiểu Java.

Ví dụ DTO (tách file):

```java
import java.math.BigDecimal;

public record ProductResponse(Long id, String name, BigDecimal price) {
    static ProductResponse from(Product p) {
        return new ProductResponse(p.getId(), p.getName(), p.getPrice());
    }
}
```

Ví dụ Service (điều chỉnh package, entity/repository và import theo Shopcore):

```java
import java.math.BigDecimal;
import java.util.NoSuchElementException;
import org.springframework.cache.annotation.Cacheable;
import org.springframework.cache.annotation.CacheEvict;
import org.springframework.stereotype.Service;

@Service
public class ProductService {
    private final ProductRepository repository;
    public ProductService(ProductRepository repository) {
        this.repository = repository;
    }

    @Cacheable(cacheNames = "products", key = "#p0")
    public ProductResponse getProductById(Long id) {
        System.out.println("DB READ id=" + id); // lab only
        return ProductResponse.from(repository.findById(id).orElseThrow());
    }

    @CacheEvict(cacheNames = "products", key = "#p0")
    public ProductResponse updatePrice(Long id, BigDecimal price) {
        Product p = repository.findById(id).orElseThrow();
        p.setPrice(price);
        return ProductResponse.from(repository.save(p));
    }
}
```

`#p0` là tham số đầu tiên, tương đương `#id` khi Spring biết tên tham số. `products::1` là Redis key mặc định. Value là DTO return. Không dùng self-invocation (`this.getProductById`) để test cache.

Bài tập Controller: tạo GET `/products/{id}` và PATCH `/products/{id}/price` nhận `{"price":15000000}`; gọi service trên. Chọn ID thật trong DB. Ví dụ API sau khi bạn triển khai Controller (thêm token nếu project bảo vệ API):

```bash
curl http://localhost:8080/products/1
curl http://localhost:8080/products/1
curl -X PATCH http://localhost:8080/products/1/price \
  -H 'Content-Type: application/json' -d '{"price":15000000}'
curl http://localhost:8080/products/1
```

| Hành động | Kỳ vọng |
|---|---|
| GET lần 1 | Cache miss, DB READ, tạo key |
| GET lần 2 trong TTL | Cache hit, không DB READ |
| PATCH | DB đổi, key bị xóa khi method thành công |
| GET tiếp theo | DB READ, tạo key với giá mới |
| Chờ quá TTL | Key biến mất; GET tạo lại |

Thử thay `@CacheEvict` bằng `@CachePut` (import annotation tương ứng); quan sát key được ghi ngay bằng DTO trả về, không cần chờ GET. Nếu cache danh sách riêng, cần invalidation cho danh sách đó nữa.

### 7. Mini challenge — Race Condition

Mô phỏng bằng hai terminal Redis CLI hoặc đọc giá cũ từ DB rồi cố ý trì hoãn ghi cache:

1. B đọc giá cũ (10 triệu), chưa SET cache.
2. A cập nhật DB thành 15 triệu và DEL cache.
3. B SET giá 10 triệu vào cache.
4. Kiểm tra giá DB khác cache.

Giải thích vì sao annotation không khiến hai hệ thống trở thành một transaction. TTL chỉ giới hạn thời gian dữ liệu cũ tồn tại; after-commit giúp tránh xóa trước commit nhưng không giải quyết mọi race condition. Không cần triển khai distributed lock trong lab này.

### 8. Hoàn thành Lab 01

- [ ] Redis PING thành công, Redis Insight kết nối được.
- [ ] Biết SET/GET/DEL/TTL/SCAN.
- [ ] Giải thích Named Volume và AOF; chứng minh persistence.
- [ ] Chứng minh Cache Hit/Miss và Eviction bằng log + Insight.
- [ ] Giải thích được Race Condition.

Dọn lab nếu muốn giữ dữ liệu: `docker compose down`. Nếu chắc chắn không cần dữ liệu lab: `docker compose down -v` (xóa Volume của project này).

---

## Lab 02 — Redis-compatible Cache trên AWS Cloud (Amazon ElastiCache)

**Lựa chọn:** AWS ElastiCache Serverless for Valkey (tương thích giao thức Redis, không phải Redis OSS nguyên bản). Dùng AWS CLI, không yêu cầu AWS Console. Nếu muốn tự quản lý Redis nguyên bản trên cloud, có thể chạy Compose của Lab 01 trên EC2, nhưng lab này tập trung vào managed service.

### 1. Kiến trúc

```mermaid
flowchart LR
  Dev[Developer / AWS CLI] --> EC2[EC2: Spring Boot hoặc CLI]
  subgraph VPC[AWS VPC]
    EC2 -->|TLS 6379| Cache[(ElastiCache Serverless)]
  end
```

EC2 là máy client thực hành; ElastiCache là cache do AWS quản lý. Không mở Redis ra Internet. Chọn VPC access, không dùng public endpoint. AWS CLI có thể chạy local/CloudShell để tạo tài nguyên; CloudShell thông thường không nhất thiết truy cập được private endpoint.

**Chi phí:** ElastiCache và EC2 có thể tính phí kể cả ít sử dụng. Không giả định Free Tier. Xem https://aws.amazon.com/elasticache/pricing/ và https://aws.amazon.com/ec2/pricing/ trước khi tạo. Dọn ngay khi học xong. Không tạo NAT Gateway chỉ để làm lab này.

### 2. Chuẩn bị VPC và EC2

Yêu cầu: AWS CLI v2 đã xác thực, IAM có quyền EC2/ElastiCache cần thiết; một EC2 Linux đã chạy trong VPC ở Singapore, có cách đăng nhập SSH hoặc SSM, có Docker (hoặc valkey-cli hỗ trợ TLS). Có ít nhất hai subnet phù hợp ở các AZ khác nhau; dùng subnet trong cùng VPC với EC2. Lab dùng EC2 có sẵn để tránh tự ý tạo thêm tài nguyên; nếu chưa có, xem hướng dẫn EC2 ở cuối file. Tất cả lệnh AWS bên dưới chạy trên shell quản trị có AWS CLI. Không cấp quyền Administrator chỉ vì lab.

```bash
export AWS_DEFAULT_REGION=ap-southeast-1
aws sts get-caller-identity
aws ec2 describe-vpcs --query 'Vpcs[].{ID:VpcId,Default:IsDefault}' --output table
aws ec2 describe-instances --filters Name=instance-state-name,Values=running \
  --query 'Reservations[].Instances[].{ID:InstanceId,VPC:VpcId,SG:SecurityGroups[].GroupId}' --output json
```

Điền ID thực tế (không copy placeholder):

```bash
VPC_ID=vpc-REPLACE
EC2_SG=sg-REPLACE
CACHE_NAME=shopcore-cache-lab
aws ec2 describe-subnets --filters Name=vpc-id,Values="$VPC_ID" \
  --query 'Subnets[].{ID:SubnetId,AZ:AvailabilityZone}' --output table
SUBNET_A=subnet-REPLACE
SUBNET_B=subnet-REPLACE
```

Tạo Security Group riêng cho cache, chỉ cho phép từ SG của EC2:

```bash
CACHE_SG=$(aws ec2 create-security-group \
  --group-name shopcore-cache-lab-sg \
  --description 'Lab cache access from EC2 only' \
  --vpc-id "$VPC_ID" --query GroupId --output text)
aws ec2 authorize-security-group-ingress --group-id "$CACHE_SG" \
  --protocol tcp --port 6379-6380 --source-group "$EC2_SG"
echo "$CACHE_SG"
```

Ghi lại ID này để dọn dẹp. SG của EC2 cần cho phép outbound tới cache. Port 6380 được dùng cho read-optimized endpoint của Serverless; lab chủ yếu sử dụng 6379. Không dùng `0.0.0.0/0` làm nguồn inbound cho cache. Cấu hình lab dùng truy cập mạng giới hạn bằng SG, TLS; chưa triển khai RBAC/IAM authentication riêng cho cache, không dùng cho production.

### 3. Tạo managed cache

```bash
aws elasticache create-serverless-cache \
  --serverless-cache-name "$CACHE_NAME" \
  --engine valkey \
  --subnet-ids "$SUBNET_A" "$SUBNET_B" \
  --security-group-ids "$CACHE_SG"

aws elasticache describe-serverless-caches \
  --serverless-cache-name "$CACHE_NAME" \
  --query 'ServerlessCaches[0].{Status:Status,Endpoint:Endpoint,Engine:Engine}' \
  --output json
```

Chạy lại describe đến khi trạng thái `available`. Nếu API yêu cầu thêm subnet hoặc quyền service-linked role, đọc lỗi cụ thể và tài liệu chính thức, không mở rộng quyền một cách tùy tiện.

```bash
aws elasticache describe-serverless-caches \
  --serverless-cache-name "$CACHE_NAME" \
  --query 'ServerlessCaches[0].Endpoint.Address' --output text
```

Copy endpoint DNS. Endpoint không phải HTTP URL, không thêm `https://`. Không hard-code IP vì dịch vụ có thể thay đổi IP.

### 4. Kiểm tra kết nối từ EC2

Đăng nhập EC2 bằng phương thức đã thiết lập. Các lệnh sau chạy **trên EC2**, không phải CloudShell thông thường. Nếu EC2 có Docker và quyền pull image:

```bash
CACHE_HOST='REPLACE_WITH_ENDPOINT'
docker run --rm -it redis:7.4 redis-cli -c --tls -h "$CACHE_HOST" -p 6379
```

Hoặc dùng `valkey-cli -c --tls -h "$CACHE_HOST" -p 6379` nếu đã cài. `-c` hỗ trợ chuyển hướng cluster; `--tls` mã hóa kết nối.

```redis
PING
SET lab:cloud:product:1 '{"id":1,"name":"iPhone"}' EX 120
GET lab:cloud:product:1
TTL lab:cloud:product:1
DEL lab:cloud:product:1
GET lab:cloud:product:1
```

Kỳ vọng: PONG, SET OK, đọc đúng JSON, TTL giảm dần, GET sau DEL trả nil. Nếu timeout: kiểm tra VPC, subnet, SG inbound/outbound, DNS. Nếu lỗi TLS: kiểm tra client TLS, hostname, CA trust; không tắt xác minh chứng chỉ như cách sửa mặc định. Nếu NOAUTH: kiểm tra cấu hình user group của cache và sử dụng credential đúng quy trình.

### 5. Kết nối Spring Boot với cloud (bài tập mở rộng)

Deploy ứng dụng Shopcore trên EC2 trong VPC; PostgreSQL phải truy cập được từ ứng dụng. Giữ nguyên Service/CacheConfig của Lab 01. Tạo `application-cloud.yml` cho Spring Boot 3.x:

```yaml
spring:
  data:
    redis:
      cluster:
        nodes:
          - ${REDIS_ENDPOINT}:6379
      ssl:
        enabled: true
      timeout: 3s
  cache:
    type: redis
```

Không đồng thời giữ cấu hình Redis local dạng standalone trong profile cloud. Cấu hình trên giả định lab cache không yêu cầu credential; nếu có authentication, cấu hình theo loại auth và không commit secret lên Git.

```bash
export REDIS_ENDPOINT='REPLACE_WITH_ENDPOINT'
java -jar target/shopcore.jar --spring.profiles.active=cloud
```

Thay tên JAR thật, cấu hình DB và các biến ứng dụng cần thiết. Thử API GET hai lần và PATCH như Lab 01. Nếu app chưa deploy được, hoàn thành phần CLI trước: đó đã là mục tiêu bắt buộc của Lab 02. Không cần public port ứng dụng để thử: curl localhost trên EC2.

**Bài tập:** giải thích vì sao đổi từ local sang cloud chủ yếu thay đổi connection config, không phải `@Cacheable`. Tìm key bằng CLI trên EC2; thử TTL và xóa key test. Không chạy FLUSHALL trên môi trường dùng chung. Không cần public Redis Insight; có thể dùng CLI từ EC2 hoặc thiết kế kết nối private phù hợp sau.

### 6. Dọn tài nguyên AWS — bắt buộc

Quay lại shell quản trị có AWS CLI và các biến ở bước 2:

```bash
aws elasticache delete-serverless-cache --serverless-cache-name "$CACHE_NAME"
aws elasticache describe-serverless-caches --serverless-cache-name "$CACHE_NAME"
```

Chạy lại describe đến khi cache không còn tồn tại (not found). Sau khi network interface của cache được AWS giải phóng:

```bash
aws ec2 delete-security-group --group-id "$CACHE_SG"
```

Nếu SG báo dependency violation, đợi cache và interface được giải phóng rồi thử lại. Kiểm tra EC2: nếu bạn tạo riêng EC2 cho lab, terminate đúng instance và kiểm tra EBS/EIP/snapshot còn dư; không terminate EC2 đang dùng cho project khác. Kiểm tra Cost Explorer sau đó; dữ liệu billing có độ trễ và không đảm bảo chi phí bằng 0 ngay.

### 7. Hoàn thành Lab 02

- [ ] Tạo ElastiCache qua CLI, trạng thái available.
- [ ] Giải thích endpoint, VPC, Security Group và TLS.
- [ ] EC2 kết nối được và chạy SET/GET/TTL/DEL.
- [ ] Giải thích self-managed Redis và managed ElastiCache.
- [ ] (Mở rộng) Spring Boot dùng cache cloud mà không sửa logic nghiệp vụ.
- [ ] Xóa cache và SG của lab, kiểm tra tài nguyên phát sinh phí.

## Tổng kết kiến thức cần tự trả lời

1. Redis và Redis Insight khác nhau ở đâu?
2. Bind Mount khác Named Volume như thế nào? AOF khác Volume thế nào?
3. Cache Name, Cache Key và Redis Value là gì?
4. Khi nào dùng @Cacheable, @CacheEvict, @CachePut?
5. Vì sao annotation không giải quyết mọi Race Condition?
6. Tại sao Redis local dùng localhost, Redis trong Compose dùng service name, ElastiCache dùng DNS endpoint?
7. AWS chịu trách nhiệm quản lý gì khi dùng ElastiCache, bạn chịu trách nhiệm gì?

## Tài liệu chính thức

- Redis Docker: https://redis.io/tutorials/operate/orchestration/docker/
- Redis Insight: https://redis.io/docs/latest/operate/redisinsight/install/install-on-docker/
- Redis persistence: https://redis.io/docs/latest/management/persistence/
- AWS ElastiCache VPC: https://docs.aws.amazon.com/AmazonElastiCache/latest/dg/getting-started-valkey-vpc.html
- AWS CLI create-serverless-cache: https://docs.aws.amazon.com/cli/latest/reference/elasticache/create-serverless-cache.html
- AWS kết nối cache: https://docs.aws.amazon.com/AmazonElastiCache/latest/dg/GettingStarted.serverless-valkey.step2.html
- EC2 Getting Started: https://docs.aws.amazon.com/AWSEC2/latest/UserGuide/EC2_GetStarted.html

**Phạm vi kiểm chứng:** các lệnh được soạn theo tài liệu chính thức; chưa thực thi trên Docker, Shopcore hay tài khoản AWS của bạn. Điều chỉnh package, API, subnet, IAM và cấu hình theo môi trường thật.
