# Lab 2 — Private Amazon ElastiCache from a local Spring Boot application

I connected a Spring Boot Product API on my Mac to **Amazon ElastiCache Serverless for Valkey** in a private AWS VPC. I configured AWS resources through the console and used AWS Client VPN to reach the cache. The application kept H2 in memory on the Mac as its database. The final test on AWS verified a cache miss, a cache hit, and list invalidation after POST, PUT, and DELETE.

## Architecture

![Developer Mac running Spring Boot and H2, connecting through AWS Client VPN to private ElastiCache in the lab VPC](docs/assets/lab-2-aws-architecture.png)

The Mac opens the VPN tunnel over **UDP 443**. Inside the tunnel, Spring Boot uses the ElastiCache hostname and connects over **TCP 6379 with TLS**. With split tunneling enabled, the VPC route goes through the VPN and ordinary web traffic uses the Mac's normal network connection.

I also explored the public cache option. The console required IAM authentication for that endpoint, which would have added IAM credentials and token signing to the application setup. I chose a private endpoint with a password-authenticated ElastiCache user so I could focus this lab on VPC access, VPN routing, and Spring Cache behavior.

## Tasks and decisions

| Task | What I did | Why it mattered |
| --- | --- | --- |
| **1. Build the VPC** | Created `lab-redis` in `us-east-1` with IPv4 CIDR `10.0.0.0/24` and three private subnets across Availability Zones. Checked the VPC route `10.0.0.0/24 → local`. | The subnets give ElastiCache private network placement. The local route lets traffic reach addresses across the same VPC, including subnets in different AZs. |
| **2. Create the private cache** | Created the Valkey serverless cache, waited for **Available**, and recorded its endpoint hostname and port. | DNS resolves the hostname to private addresses. Using the hostname lets the client follow those DNS records and verify the server certificate during TLS. |
| **3. Configure cache access** | Created an ElastiCache user with password authentication, assigned an Access String, added the user to a user group, and attached that group to the cache. | The user authenticates the application. The Access String controls the commands and key patterns available to that user. [ElastiCache access control](https://docs.aws.amazon.com/AmazonElastiCache/latest/dg/Clusters.RBAC.html) |
| **4. Configure security groups** | Applied one security group to the Client VPN association and another to ElastiCache. Allowed the cache's inbound TCP `6379` from the VPN security group, with corresponding outbound access on the VPN side. | The security groups control network access before Redis authentication. Referencing the VPN group bounds cache access to the intended AWS network path. [AWS Client VPN security group rules](https://docs.aws.amazon.com/vpn/latest/clientvpn-admin/how-it-works.html) |
| **5. Configure VPN certificates** | Generated a lab CA and distinct server and client certificates. Imported the server certificate and its chain into ACM, configured mutual authentication on Client VPN, and added the client certificate and private key to the downloaded `.ovpn` profile. | The Mac validates the VPN server certificate. AWS validates the client certificate and the client's proof that it holds the matching private key. [AWS Client VPN certificate setup](https://docs.aws.amazon.com/vpn/latest/clientvpn-admin/add-config-file-cert-key.html) |
| **6. Associate a subnet and authorize access** | Associated the VPN with a private subnet, checked the VPN route for `10.0.0.0/24`, authorized access to that destination, and enabled split tunneling. Reconnected the Mac to apply the route. | The association gives Client VPN an entry point to the VPC. The route directs traffic there, the authorization rule permits the client to use the destination, and split tunneling keeps ordinary Internet traffic on the normal connection. [AWS Client VPN routes](https://docs.aws.amazon.com/vpn/latest/clientvpn-admin/cvpn-working-routes.html) · [Split tunneling](https://docs.aws.amazon.com/vpn/latest/clientvpn-admin/split-tunnel-vpn.html) |
| **7. Configure Spring Boot** | Used the `cloud` profile with the ElastiCache endpoint as a Redis Cluster node, TLS enabled, and the ElastiCache user credentials. | The cache connection settings are selected when the application starts. The Product API continues to use local H2 for persistence. |
| **8. Verify the application** | Ran the [macOS smoke test](redis-product-lab/check-aws-redis.command), traced the initial failure to a Redis command, updated cache invalidation, and reran the test against AWS. | The test exercises the same API and cache operations that the application uses. It verifies that the cache is reached, used, and refreshed when data changes. |

## How a request reaches the cache

1. **DNS** resolves the ElastiCache hostname to private addresses in `10.0.0.0/24`.
2. **Routing** sends traffic for that range into the VPN tunnel. The associated subnet provides entry into the VPC.
3. **Network access** depends on the Client VPN authorization rule and the security groups. The cache security group must allow the traffic to reach TCP `6379`.
4. **TLS and Redis authentication** protect and authenticate the cache connection. Redis then checks the requested command and key against the user's Access String. The VPN certificates and Redis authentication serve different connections.
5. **Spring Cache** checks `products::<id>` before calling the service method. On a miss, the method reads H2 and Spring stores the result in ElastiCache. On a hit, Spring returns the cached value before the method runs. The app configures a 60-second TTL.

## Problems I reproduced and fixed

### 1. The VPN client could not import the profile

The downloaded `.ovpn` profile contained the endpoint and CA certificate. Mutual authentication also required the client certificate and its private key. I added the `<cert>` and `<key>` sections and imported the completed profile. The profile with the embedded private key stays on the local machine.

### 2. Connecting the VPN disrupted web access

The local AWS VPN Client log contained `redirect-gateway def1`. That explained why Internet traffic was going through the tunnel. I enabled split tunneling, checked the VPN route table, and reconnected. The next client log showed the `10.0.0.0/24` route being installed. [AWS split-tunnel behavior](https://docs.aws.amazon.com/vpn/latest/clientvpn-admin/split-tunnel-vpn.html)

### 3. The private route worked, but TCP `6379` timed out

DNS returned private addresses, and the Mac routed them through `utun6`, its VPN interface for that session. A direct TCP probe still timed out. I checked the groups actually attached to the cache and VPN, allowed TCP `6379` from the VPN group, and waited for the cache to finish modifying. The next TCP probe succeeded. A timeout described where the connection stopped, so I used the route check and the direct port probe to narrow it down.

### 4. POST returned HTTP 500 after inserting into H2

The relevant lines appeared in the **local Spring Boot log**:

```text
Hibernate: insert into products ...
Invalidating entire cache ... caches=[productList]
ERR unknown command 'keys', with args beginning with: productList::*
```

The old `@CacheEvict(allEntries = true)` asked Spring to clear the list cache. The cache writer sent `KEYS productList::*` to find entries, and this ElastiCache endpoint rejected the command. The Redis error was returned over the established connection and logged locally by Lettuce.

`getAllProducts()` has one cached result, so I gave it the fixed key `productList::all`. POST, PUT, and DELETE now delete that exact key. PUT and DELETE also evict the affected `products::<id>` entry. [Product service implementation](redis-product-lab/src/main/java/com/example/productlab/service/ProductService.java)

## Run the test and read the evidence

1. On a fresh checkout, create `redis-product-lab/src/main/resources/application-cloud.yml` locally. Under `spring.data.redis`, set `cluster.nodes` to your private endpoint with its port, enable `ssl.enabled`, and set the ElastiCache `username` and `password`. Keep that local configuration and the VPN private key out of the repository.
2. Install the project prerequisites on the Mac. The smoke test uses Java 21 or later, Maven, `curl`, and `jq`.
3. Connect the AWS VPN profile and wait for **Connected**. Open [check-aws-redis.command](redis-product-lab/check-aws-redis.command) from Finder. It builds the project, starts Spring Boot with the `cloud` profile on an available loopback port, and cleans up its application process on exit.
4. Open the printed log directory under `redis-product-lab/target/cloud-check.*`. `build.log` records Maven output, `app.log` captures Spring Boot and Lettuce output, and `result.log` records the API checks. The script enables `org.springframework.cache.interceptor=TRACE` and redirects both Java output streams to `app.log`.

On the final AWS run, the logs showed:

| Check | Evidence |
| --- | --- |
| First `GET /products/1` | `No cache entry for key '1'`, then `DB_READ product id=1`, then `Creating cache entry for key '1'`. |
| Second `GET /products/1` | `Cache entry for key '1' found in cache(s) [products]` and `DB_READ moi: 0` in the test output. Both requests returned the same product and price. |
| POST, PUT, and DELETE | Spring logged `Invalidating cache key [all]`. The list then showed the new product, showed its updated price, and omitted it after deletion. |

## What I would check first next time

- **Work from the network toward the application.** Check VPN state, DNS, the interface used for the private route, and TCP `6379`. Then read TLS errors, Redis authentication errors, and command responses. A Redis command error means the client reached the server and got a reply.
- **Use two independent signals to prove a cache hit.** Look for a Spring Cache hit and verify that the database-read log did not appear for the same request. Two identical HTTP responses alone are insufficient evidence.
- **Prefer deleting a known key when there is only one entry.** A fixed key for the unfiltered product list made the invalidation match the data being cached and removed the need for wildcard discovery.
- **Read the log before retrying a write.** In this lab, H2 logged an insert before the cache step failed. An HTTP `500` alone does not establish whether a database write took effect.

**Lab status:** The application and cache behavior passed against AWS. Cleanup was outside the verification run. After the final practice session, review and remove resources created solely for this lab, including the cache and Client VPN endpoint, then check billing for remaining lab resources.
