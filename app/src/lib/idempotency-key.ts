export class IdempotencyKeyLease {
  private key: string | null = null;

  constructor(
    private readonly generate: () => string = () => crypto.randomUUID(),
  ) {}

  getOrCreate(): string {
    this.key ??= this.generate();
    return this.key;
  }

  reset(): void {
    this.key = null;
  }
}
